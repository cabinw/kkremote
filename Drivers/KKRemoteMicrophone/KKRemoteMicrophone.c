#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

//==================================================================================================
// Constants & Object IDs
//==================================================================================================

enum {
    kObjectID_PlugIn = kAudioObjectPlugInObject, // 1
    kObjectID_Device = 2,
    kObjectID_Stream_Input = 3,
    kObjectID_Stream_Output = 4,
    kObjectID_Volume_Input_Master = 5,
    kObjectID_Mute_Input_Master = 6
};

enum {
    kConfigChangeAction_SampleRate = 1
};

#define kPlugInBundleID      CFSTR("com.cabinw.kkremote.microphone")
#define kPlugInResourcePath  CFSTR("")
#define kDeviceName          CFSTR("KKRemote Microphone")
#define kDeviceManufacturer  CFSTR("KKRemote")
#define kDeviceUID           CFSTR("com.cabinw.kkremote.microphone.device")
#define kDeviceModelUID      CFSTR("com.cabinw.kkremote.microphone.model")

#define kRingBufferFrames    65536U
#define kRingBufferMask      (kRingBufferFrames - 1U)
#define kRingBufferChannels  2U
#define kRingSafetyMargin    4096U

#define kZeroTimeStampPeriod 16384U
#define kSafetyOffsetFrames  64U

#define kMinVolumeDB         (-96.0f)
#define kMaxVolumeDB         (0.0f)

static const Float64 kSupportedSampleRates[] = { 16000.0, 44100.0, 48000.0 };
static const size_t kSupportedSampleRateCount =
    sizeof(kSupportedSampleRates) / sizeof(kSupportedSampleRates[0]);

//==================================================================================================
// Driver State
//==================================================================================================

static AudioServerPlugInHostRef gHost = NULL;
static pthread_mutex_t gStateMutex = PTHREAD_MUTEX_INITIALIZER;

static _Atomic uint32_t gRefCount = 0;
static _Atomic Float64 gSampleRate = 48000.0;
static uint64_t gIOCount = 0;

static _Atomic uint64_t gAnchorHostTime = 0;
static _Atomic uint64_t gClockSeed = 1;
static _Atomic double gHostTicksPerFrame = 0.0;

static _Atomic float gVolumeScalar = 1.0f;
static _Atomic float gVolumeGain = 1.0f;
static _Atomic uint32_t gMuted = 0;

static _Atomic uint64_t gValidStart = 0;
static _Atomic uint64_t gValidEnd = 0;
static float gRingBuffer[kRingBufferFrames * kRingBufferChannels];

//==================================================================================================
// Helpers
//==================================================================================================

static void UpdateHostTicksPerFrame(Float64 sampleRate) {
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    double ticksPerSecond = 1000000000.0 * (double)tb.denom / (double)tb.numer;
    atomic_store_explicit(&gHostTicksPerFrame, ticksPerSecond / sampleRate, memory_order_release);
}

static bool NormalizeSupportedSampleRate(Float64 rate, Float64* outNormalized) {
    for (size_t i = 0; i < kSupportedSampleRateCount; ++i) {
        if (fabs(rate - kSupportedSampleRates[i]) < 0.01) {
            if (outNormalized != NULL) {
                *outNormalized = kSupportedSampleRates[i];
            }
            return true;
        }
    }
    return false;
}

static AudioStreamBasicDescription MakeStreamFormat(Float64 sampleRate) {
    AudioStreamBasicDescription desc;
    memset(&desc, 0, sizeof(desc));
    desc.mSampleRate = sampleRate;
    desc.mFormatID = kAudioFormatLinearPCM;
    desc.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    desc.mBytesPerPacket = 8;
    desc.mFramesPerPacket = 1;
    desc.mBytesPerFrame = 8;
    desc.mChannelsPerFrame = kRingBufferChannels;
    desc.mBitsPerChannel = 32;
    return desc;
}

static float ClampFloat(float value, float minVal, float maxVal) {
    if (value < minVal) return minVal;
    if (value > maxVal) return maxVal;
    return value;
}

static float ScalarToDecibels(float scalar) {
    float clamped = ClampFloat(scalar, 0.0f, 1.0f);
    return kMinVolumeDB + clamped * (kMaxVolumeDB - kMinVolumeDB);
}

static float DecibelsToScalar(float decibels) {
    float clamped = ClampFloat(decibels, kMinVolumeDB, kMaxVolumeDB);
    return (clamped - kMinVolumeDB) / (kMaxVolumeDB - kMinVolumeDB);
}

static float ScalarToGain(float scalar) {
    float clamped = ClampFloat(scalar, 0.0f, 1.0f);
    if (clamped <= 0.0f) return 0.0f;
    if (clamped >= 1.0f) return 1.0f;
    return powf(10.0f, ScalarToDecibels(clamped) / 20.0f);
}

static void SetVolumeFromScalar(float scalar) {
    float clamped = ClampFloat(scalar, 0.0f, 1.0f);
    atomic_store_explicit(&gVolumeScalar, clamped, memory_order_release);
    atomic_store_explicit(&gVolumeGain, ScalarToGain(clamped), memory_order_release);
}

static void NotifyPropertiesChanged(AudioObjectID objectID,
                                    UInt32 count,
                                    const AudioObjectPropertyAddress* addresses) {
    if (gHost != NULL && gHost->PropertiesChanged != NULL && count > 0 && addresses != NULL) {
        gHost->PropertiesChanged(gHost, objectID, count, addresses);
    }
}

static bool ObjectMatchesClassList(AudioObjectID objID,
                                   UInt32 qualifierDataSize,
                                   const void* qualifierData) {
    if (qualifierDataSize == 0 || qualifierData == NULL) {
        return true;
    }
    UInt32 count = qualifierDataSize / (UInt32)sizeof(AudioClassID);
    if (count == 0) {
        return true;
    }
    const AudioClassID* classes = (const AudioClassID*)qualifierData;
    for (UInt32 i = 0; i < count; ++i) {
        AudioClassID c = classes[i];
        if (c == kAudioObjectClassID || c == kAudioObjectClassIDWildcard) {
            return true;
        }
        switch (objID) {
            case kObjectID_PlugIn:
                if (c == kAudioPlugInClassID) return true;
                break;
            case kObjectID_Device:
                if (c == kAudioDeviceClassID) return true;
                break;
            case kObjectID_Stream_Input:
            case kObjectID_Stream_Output:
                if (c == kAudioStreamClassID) return true;
                break;
            case kObjectID_Volume_Input_Master:
                if (c == kAudioControlClassID ||
                    c == kAudioLevelControlClassID ||
                    c == kAudioVolumeControlClassID) {
                    return true;
                }
                break;
            case kObjectID_Mute_Input_Master:
                if (c == kAudioControlClassID ||
                    c == kAudioBooleanControlClassID ||
                    c == kAudioMuteControlClassID) {
                    return true;
                }
                break;
            default:
                break;
        }
    }
    return false;
}

static UInt32 CollectDeviceOwnedObjects(AudioObjectPropertyScope scope,
                                        UInt32 qualifierDataSize,
                                        const void* qualifierData,
                                        AudioObjectID* outIDs,
                                        UInt32 maxCount) {
    static const AudioObjectID kAllOwned[] = {
        kObjectID_Stream_Input,
        kObjectID_Stream_Output,
        kObjectID_Volume_Input_Master,
        kObjectID_Mute_Input_Master
    };
    UInt32 written = 0;
    for (size_t i = 0; i < sizeof(kAllOwned) / sizeof(kAllOwned[0]); ++i) {
        AudioObjectID id = kAllOwned[i];
        if (scope == kAudioObjectPropertyScopeInput) {
            if (id == kObjectID_Stream_Output) continue;
        } else if (scope == kAudioObjectPropertyScopeOutput) {
            if (id != kObjectID_Stream_Output) continue;
        } else if (scope != kAudioObjectPropertyScopeGlobal) {
            continue;
        }
        if (!ObjectMatchesClassList(id, qualifierDataSize, qualifierData)) {
            continue;
        }
        if (outIDs != NULL && written < maxCount) {
            outIDs[written] = id;
        }
        written += 1;
    }
    return written;
}

static void ResetRingBufferState(void) {
    atomic_store_explicit(&gValidStart, 0, memory_order_release);
    atomic_store_explicit(&gValidEnd, 0, memory_order_release);
    memset(gRingBuffer, 0, sizeof(gRingBuffer));
}

static bool IsValidStreamFormat(const AudioStreamBasicDescription* fmt, Float64* outRate) {
    if (fmt == NULL) return false;
    if (fmt->mFormatID != kAudioFormatLinearPCM) return false;
    AudioFormatFlags expectedFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    if ((fmt->mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked |
                              kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsNonInterleaved)) != expectedFlags) {
        return false;
    }
    if (fmt->mChannelsPerFrame != kRingBufferChannels) return false;
    if (fmt->mBitsPerChannel != 32) return false;
    if (fmt->mFramesPerPacket != 1) return false;
    if (fmt->mBytesPerFrame != 8 || fmt->mBytesPerPacket != 8) return false;
    return NormalizeSupportedSampleRate(fmt->mSampleRate, outRate);
}

static OSStatus RequestOrApplySampleRate(Float64 newRate) {
    Float64 normalized = 48000.0;
    if (!NormalizeSupportedSampleRate(newRate, &normalized)) {
        return kAudioDeviceUnsupportedFormatError;
    }
    Float64 current = atomic_load_explicit(&gSampleRate, memory_order_acquire);
    if (fabs(normalized - current) < 0.01) {
        return kAudioHardwareNoError;
    }
    uintptr_t encodedRate = (uintptr_t)(uint64_t)llround(normalized);
    if (gHost != NULL && gHost->RequestDeviceConfigurationChange != NULL) {
        return gHost->RequestDeviceConfigurationChange(
            gHost,
            kObjectID_Device,
            kConfigChangeAction_SampleRate,
            (void*)encodedRate);
    }
    pthread_mutex_lock(&gStateMutex);
    atomic_store_explicit(&gSampleRate, normalized, memory_order_release);
    UpdateHostTicksPerFrame(normalized);
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

//==================================================================================================
// Driver Interface Declarations
//==================================================================================================

static HRESULT STDMETHODCALLTYPE Driver_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG STDMETHODCALLTYPE Driver_AddRef(void* inDriver);
static ULONG STDMETHODCALLTYPE Driver_Release(void* inDriver);
static OSStatus STDMETHODCALLTYPE Driver_Initialize(AudioServerPlugInDriverRef inDriver,
                                                    AudioServerPlugInHostRef inHost);
static OSStatus STDMETHODCALLTYPE Driver_CreateDevice(AudioServerPlugInDriverRef inDriver,
                                                      CFDictionaryRef inDescription,
                                                      const AudioServerPlugInClientInfo* inClientInfo,
                                                      AudioObjectID* outDeviceObjectID);
static OSStatus STDMETHODCALLTYPE Driver_DestroyDevice(AudioServerPlugInDriverRef inDriver,
                                                       AudioObjectID inDeviceObjectID);
static OSStatus STDMETHODCALLTYPE Driver_AddDeviceClient(AudioServerPlugInDriverRef inDriver,
                                                         AudioObjectID inDeviceObjectID,
                                                         const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus STDMETHODCALLTYPE Driver_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver,
                                                            AudioObjectID inDeviceObjectID,
                                                            const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus STDMETHODCALLTYPE Driver_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                                          AudioObjectID inDeviceObjectID,
                                                                          UInt64 inChangeAction,
                                                                          void* inChangeInfo);
static OSStatus STDMETHODCALLTYPE Driver_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                                        AudioObjectID inDeviceObjectID,
                                                                        UInt64 inChangeAction,
                                                                        void* inChangeInfo);
static Boolean STDMETHODCALLTYPE Driver_HasProperty(AudioServerPlugInDriverRef inDriver,
                                                    AudioObjectID inObjectID,
                                                    pid_t inClientProcessID,
                                                    const AudioObjectPropertyAddress* inAddress);
static OSStatus STDMETHODCALLTYPE Driver_IsPropertySettable(AudioServerPlugInDriverRef inDriver,
                                                            AudioObjectID inObjectID,
                                                            pid_t inClientProcessID,
                                                            const AudioObjectPropertyAddress* inAddress,
                                                            Boolean* outIsSettable);
static OSStatus STDMETHODCALLTYPE Driver_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver,
                                                             AudioObjectID inObjectID,
                                                             pid_t inClientProcessID,
                                                             const AudioObjectPropertyAddress* inAddress,
                                                             UInt32 inQualifierDataSize,
                                                             const void* inQualifierData,
                                                             UInt32* outDataSize);
static OSStatus STDMETHODCALLTYPE Driver_GetPropertyData(AudioServerPlugInDriverRef inDriver,
                                                         AudioObjectID inObjectID,
                                                         pid_t inClientProcessID,
                                                         const AudioObjectPropertyAddress* inAddress,
                                                         UInt32 inQualifierDataSize,
                                                         const void* inQualifierData,
                                                         UInt32 inDataSize,
                                                         UInt32* outDataSize,
                                                         void* outData);
static OSStatus STDMETHODCALLTYPE Driver_SetPropertyData(AudioServerPlugInDriverRef inDriver,
                                                         AudioObjectID inObjectID,
                                                         pid_t inClientProcessID,
                                                         const AudioObjectPropertyAddress* inAddress,
                                                         UInt32 inQualifierDataSize,
                                                         const void* inQualifierData,
                                                         UInt32 inDataSize,
                                                         const void* inData);
static OSStatus STDMETHODCALLTYPE Driver_StartIO(AudioServerPlugInDriverRef inDriver,
                                                 AudioObjectID inDeviceObjectID,
                                                 UInt32 inClientID);
static OSStatus STDMETHODCALLTYPE Driver_StopIO(AudioServerPlugInDriverRef inDriver,
                                                AudioObjectID inDeviceObjectID,
                                                UInt32 inClientID);
static OSStatus STDMETHODCALLTYPE Driver_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver,
                                                          AudioObjectID inDeviceObjectID,
                                                          UInt32 inClientID,
                                                          Float64* outSampleTime,
                                                          UInt64* outHostTime,
                                                          UInt64* outSeed);
static OSStatus STDMETHODCALLTYPE Driver_WillDoIOOperation(AudioServerPlugInDriverRef inDriver,
                                                           AudioObjectID inDeviceObjectID,
                                                           UInt32 inClientID,
                                                           UInt32 inOperationID,
                                                           Boolean* outWillDo,
                                                           Boolean* outWillDoInPlace);
static OSStatus STDMETHODCALLTYPE Driver_BeginIOOperation(AudioServerPlugInDriverRef inDriver,
                                                          AudioObjectID inDeviceObjectID,
                                                          UInt32 inClientID,
                                                          UInt32 inOperationID,
                                                          UInt32 inIOBufferFrameSize,
                                                          const AudioServerPlugInIOCycleInfo* inIOCycleInfo);
static OSStatus STDMETHODCALLTYPE Driver_DoIOOperation(AudioServerPlugInDriverRef inDriver,
                                                       AudioObjectID inDeviceObjectID,
                                                       AudioObjectID inStreamObjectID,
                                                       UInt32 inClientID,
                                                       UInt32 inOperationID,
                                                       UInt32 inIOBufferFrameSize,
                                                       const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
                                                       void* ioMainBuffer,
                                                       void* ioSecondaryBuffer);
static OSStatus STDMETHODCALLTYPE Driver_EndIOOperation(AudioServerPlugInDriverRef inDriver,
                                                        AudioObjectID inDeviceObjectID,
                                                        UInt32 inClientID,
                                                        UInt32 inOperationID,
                                                        UInt32 inIOBufferFrameSize,
                                                        const AudioServerPlugInIOCycleInfo* inIOCycleInfo);

static AudioServerPlugInDriverInterface gDriverInterface = {
    ._reserved = NULL,
    .QueryInterface = Driver_QueryInterface,
    .AddRef = Driver_AddRef,
    .Release = Driver_Release,
    .Initialize = Driver_Initialize,
    .CreateDevice = Driver_CreateDevice,
    .DestroyDevice = Driver_DestroyDevice,
    .AddDeviceClient = Driver_AddDeviceClient,
    .RemoveDeviceClient = Driver_RemoveDeviceClient,
    .PerformDeviceConfigurationChange = Driver_PerformDeviceConfigurationChange,
    .AbortDeviceConfigurationChange = Driver_AbortDeviceConfigurationChange,
    .HasProperty = Driver_HasProperty,
    .IsPropertySettable = Driver_IsPropertySettable,
    .GetPropertyDataSize = Driver_GetPropertyDataSize,
    .GetPropertyData = Driver_GetPropertyData,
    .SetPropertyData = Driver_SetPropertyData,
    .StartIO = Driver_StartIO,
    .StopIO = Driver_StopIO,
    .GetZeroTimeStamp = Driver_GetZeroTimeStamp,
    .WillDoIOOperation = Driver_WillDoIOOperation,
    .BeginIOOperation = Driver_BeginIOOperation,
    .DoIOOperation = Driver_DoIOOperation,
    .EndIOOperation = Driver_EndIOOperation
};

static AudioServerPlugInDriverInterface* gDriverInterfacePtr = &gDriverInterface;

//==================================================================================================
// Factory & IUnknown
//==================================================================================================

__attribute__((visibility("default")))
void* KKRemoteMicrophone_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (inRequestedTypeUUID == NULL) {
        return NULL;
    }
    if (!CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return NULL;
    }
    Driver_AddRef(&gDriverInterfacePtr);
    return (void*)&gDriverInterfacePtr;
}

static HRESULT STDMETHODCALLTYPE Driver_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (outInterface == NULL) {
        return E_POINTER;
    }
    *outInterface = NULL;
    if (inDriver != &gDriverInterfacePtr) {
        return E_NOINTERFACE;
    }
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) {
        return E_NOINTERFACE;
    }
    bool match = CFEqual(requested, IUnknownUUID) ||
                 CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(requested);
    if (!match) {
        return E_NOINTERFACE;
    }
    Driver_AddRef(inDriver);
    *outInterface = &gDriverInterfacePtr;
    return S_OK;
}

static ULONG STDMETHODCALLTYPE Driver_AddRef(void* inDriver) {
    (void)inDriver;
    return atomic_fetch_add_explicit(&gRefCount, 1U, memory_order_acq_rel) + 1U;
}

static ULONG STDMETHODCALLTYPE Driver_Release(void* inDriver) {
    (void)inDriver;
    uint32_t current = atomic_load_explicit(&gRefCount, memory_order_acquire);
    while (current > 0U) {
        if (atomic_compare_exchange_weak_explicit(
                &gRefCount, &current, current - 1U, memory_order_acq_rel, memory_order_acquire)) {
            return current - 1U;
        }
    }
    return 0U;
}

//==================================================================================================
// Basic Plug-In / Device Lifecycle Operations
//==================================================================================================

static OSStatus STDMETHODCALLTYPE Driver_Initialize(AudioServerPlugInDriverRef inDriver,
                                                    AudioServerPlugInHostRef inHost) {
    if (inDriver != &gDriverInterfacePtr || inHost == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    pthread_mutex_lock(&gStateMutex);
    gHost = inHost;
    atomic_store_explicit(&gSampleRate, 48000.0, memory_order_release);
    UpdateHostTicksPerFrame(48000.0);
    gIOCount = 0;
    atomic_store_explicit(&gAnchorHostTime, mach_absolute_time(), memory_order_release);
    atomic_store_explicit(&gClockSeed, 1ULL, memory_order_release);
    SetVolumeFromScalar(1.0f);
    atomic_store_explicit(&gMuted, 0U, memory_order_release);
    ResetRingBufferState();
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_CreateDevice(AudioServerPlugInDriverRef inDriver,
                                                      CFDictionaryRef inDescription,
                                                      const AudioServerPlugInClientInfo* inClientInfo,
                                                      AudioObjectID* outDeviceObjectID) {
    (void)inDriver;
    (void)inDescription;
    (void)inClientInfo;
    (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus STDMETHODCALLTYPE Driver_DestroyDevice(AudioServerPlugInDriverRef inDriver,
                                                       AudioObjectID inDeviceObjectID) {
    (void)inDriver;
    (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus STDMETHODCALLTYPE Driver_AddDeviceClient(AudioServerPlugInDriverRef inDriver,
                                                         AudioObjectID inDeviceObjectID,
                                                         const AudioServerPlugInClientInfo* inClientInfo) {
    if (inDriver != &gDriverInterfacePtr || inClientInfo == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver,
                                                            AudioObjectID inDeviceObjectID,
                                                            const AudioServerPlugInClientInfo* inClientInfo) {
    if (inDriver != &gDriverInterfacePtr || inClientInfo == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                                          AudioObjectID inDeviceObjectID,
                                                                          UInt64 inChangeAction,
                                                                          void* inChangeInfo) {
    if (inDriver != &gDriverInterfacePtr) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    if (inChangeAction == kConfigChangeAction_SampleRate) {
        Float64 requested = (Float64)(uintptr_t)inChangeInfo;
        Float64 normalized = 48000.0;
        if (!NormalizeSupportedSampleRate(requested, &normalized)) {
            return kAudioDeviceUnsupportedFormatError;
        }
        pthread_mutex_lock(&gStateMutex);
        atomic_store_explicit(&gSampleRate, normalized, memory_order_release);
        UpdateHostTicksPerFrame(normalized);
        pthread_mutex_unlock(&gStateMutex);
    }
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver,
                                                                        AudioObjectID inDeviceObjectID,
                                                                        UInt64 inChangeAction,
                                                                        void* inChangeInfo) {
    (void)inChangeAction;
    (void)inChangeInfo;
    if (inDriver != &gDriverInterfacePtr) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    return kAudioHardwareNoError;
}

//==================================================================================================
// Property Queries & Mutations
//==================================================================================================

static Boolean PlugIn_HasProperty(const AudioObjectPropertyAddress* addr) {
    if (addr->mScope != kAudioObjectPropertyScopeGlobal ||
        addr->mElement != kAudioObjectPropertyElementMain) {
        return false;
    }
    switch (addr->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyBundleID:
        case kAudioPlugInPropertyDeviceList:
        case kAudioPlugInPropertyTranslateUIDToDevice:
        case kAudioPlugInPropertyResourceBundle:
            return true;
        default:
            return false;
    }
}

static Boolean Device_HasProperty(const AudioObjectPropertyAddress* addr) {
    if (addr->mElement != kAudioObjectPropertyElementMain) {
        return false;
    }
    switch (addr->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyModelName:
        case kAudioObjectPropertyManufacturer:
        case kAudioDevicePropertyDeviceUID:
        case kAudioDevicePropertyModelUID:
        case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyRelatedDevices:
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning:
        case kAudioDevicePropertyNominalSampleRate:
        case kAudioDevicePropertyAvailableNominalSampleRates:
        case kAudioDevicePropertyIsHidden:
        case kAudioDevicePropertyZeroTimeStampPeriod:
        case kAudioDevicePropertyClockAlgorithm:
        case kAudioDevicePropertyClockIsStable:
        case kAudioDevicePropertyWantsControlsRestored:
        case kAudioDevicePropertyWantsStreamFormatsRestored:
            return addr->mScope == kAudioObjectPropertyScopeGlobal;
        case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyStreams:
        case kAudioObjectPropertyControlList:
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertySafetyOffset:
            return addr->mScope == kAudioObjectPropertyScopeGlobal ||
                   addr->mScope == kAudioObjectPropertyScopeInput ||
                   addr->mScope == kAudioObjectPropertyScopeOutput;
        case kAudioDevicePropertyPreferredChannelsForStereo:
        case kAudioDevicePropertyPreferredChannelLayout:
            return addr->mScope == kAudioObjectPropertyScopeInput ||
                   addr->mScope == kAudioObjectPropertyScopeOutput;
        default:
            return false;
    }
}

static Boolean Stream_HasProperty(const AudioObjectPropertyAddress* addr) {
    if (addr->mScope != kAudioObjectPropertyScopeGlobal ||
        addr->mElement != kAudioObjectPropertyElementMain) {
        return false;
    }
    switch (addr->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioStreamPropertyIsActive:
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel:
        case kAudioStreamPropertyLatency:
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyPhysicalFormat:
        case kAudioStreamPropertyAvailablePhysicalFormats:
            return true;
        default:
            return false;
    }
}

static Boolean VolumeControl_HasProperty(const AudioObjectPropertyAddress* addr) {
    if ((addr->mScope != kAudioObjectPropertyScopeGlobal &&
         addr->mScope != kAudioObjectPropertyScopeInput) ||
        addr->mElement != kAudioObjectPropertyElementMain) {
        return false;
    }
    switch (addr->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioControlPropertyScope:
        case kAudioControlPropertyElement:
        case kAudioLevelControlPropertyScalarValue:
        case kAudioLevelControlPropertyDecibelValue:
        case kAudioLevelControlPropertyDecibelRange:
        case kAudioLevelControlPropertyConvertScalarToDecibels:
        case kAudioLevelControlPropertyConvertDecibelsToScalar:
            return true;
        default:
            return false;
    }
}

static Boolean MuteControl_HasProperty(const AudioObjectPropertyAddress* addr) {
    if ((addr->mScope != kAudioObjectPropertyScopeGlobal &&
         addr->mScope != kAudioObjectPropertyScopeInput) ||
        addr->mElement != kAudioObjectPropertyElementMain) {
        return false;
    }
    switch (addr->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioControlPropertyScope:
        case kAudioControlPropertyElement:
        case kAudioBooleanControlPropertyValue:
            return true;
        default:
            return false;
    }
}

static Boolean STDMETHODCALLTYPE Driver_HasProperty(AudioServerPlugInDriverRef inDriver,
                                                    AudioObjectID inObjectID,
                                                    pid_t inClientProcessID,
                                                    const AudioObjectPropertyAddress* inAddress) {
    (void)inClientProcessID;
    if (inDriver != &gDriverInterfacePtr || inAddress == NULL) {
        return false;
    }
    switch (inObjectID) {
        case kObjectID_PlugIn:
            return PlugIn_HasProperty(inAddress);
        case kObjectID_Device:
            return Device_HasProperty(inAddress);
        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            return Stream_HasProperty(inAddress);
        case kObjectID_Volume_Input_Master:
            return VolumeControl_HasProperty(inAddress);
        case kObjectID_Mute_Input_Master:
            return MuteControl_HasProperty(inAddress);
        default:
            return false;
    }
}

static OSStatus STDMETHODCALLTYPE Driver_IsPropertySettable(AudioServerPlugInDriverRef inDriver,
                                                            AudioObjectID inObjectID,
                                                            pid_t inClientProcessID,
                                                            const AudioObjectPropertyAddress* inAddress,
                                                            Boolean* outIsSettable) {
    if (inDriver != &gDriverInterfacePtr || inAddress == NULL || outIsSettable == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (!Driver_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) {
        return kAudioHardwareUnknownPropertyError;
    }
    *outIsSettable = false;
    switch (inObjectID) {
        case kObjectID_Device:
            if (inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
                *outIsSettable = true;
            }
            break;
        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            if (inAddress->mSelector == kAudioStreamPropertyVirtualFormat ||
                inAddress->mSelector == kAudioStreamPropertyPhysicalFormat) {
                *outIsSettable = true;
            }
            break;
        case kObjectID_Volume_Input_Master:
            if (inAddress->mSelector == kAudioLevelControlPropertyScalarValue ||
                inAddress->mSelector == kAudioLevelControlPropertyDecibelValue) {
                *outIsSettable = true;
            }
            break;
        case kObjectID_Mute_Input_Master:
            if (inAddress->mSelector == kAudioBooleanControlPropertyValue) {
                *outIsSettable = true;
            }
            break;
        default:
            break;
    }
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver,
                                                             AudioObjectID inObjectID,
                                                             pid_t inClientProcessID,
                                                             const AudioObjectPropertyAddress* inAddress,
                                                             UInt32 inQualifierDataSize,
                                                             const void* inQualifierData,
                                                             UInt32* outDataSize) {
    if (inDriver != &gDriverInterfacePtr || inAddress == NULL || outDataSize == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (!Driver_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) {
        return kAudioHardwareUnknownPropertyError;
    }

    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = (UInt32)sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                    *outDataSize = (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyManufacturer:
                case kAudioPlugInPropertyBundleID:
                case kAudioPlugInPropertyResourceBundle:
                    *outDataSize = (UInt32)sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwnedObjects:
                    *outDataSize = ObjectMatchesClassList(kObjectID_Device, inQualifierDataSize, inQualifierData)
                        ? (UInt32)sizeof(AudioObjectID)
                        : 0U;
                    return kAudioHardwareNoError;
                case kAudioPlugInPropertyDeviceList:
                    *outDataSize = (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = (UInt32)sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                case kAudioDevicePropertyRelatedDevices:
                    *outDataSize = (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyModelName:
                case kAudioObjectPropertyManufacturer:
                case kAudioDevicePropertyDeviceUID:
                case kAudioDevicePropertyModelUID:
                    *outDataSize = (UInt32)sizeof(CFStringRef);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwnedObjects: {
                    UInt32 count = CollectDeviceOwnedObjects(
                        inAddress->mScope, inQualifierDataSize, inQualifierData, NULL, 0);
                    *outDataSize = count * (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyStreams:
                    if (inAddress->mScope == kAudioObjectPropertyScopeGlobal) {
                        *outDataSize = 2U * (UInt32)sizeof(AudioObjectID);
                    } else {
                        *outDataSize = (UInt32)sizeof(AudioObjectID);
                    }
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyControlList:
                    if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                        *outDataSize = 0U;
                    } else {
                        *outDataSize = 2U * (UInt32)sizeof(AudioObjectID);
                    }
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyTransportType:
                case kAudioDevicePropertyClockDomain:
                case kAudioDevicePropertyDeviceIsAlive:
                case kAudioDevicePropertyDeviceIsRunning:
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                case kAudioDevicePropertyLatency:
                case kAudioDevicePropertySafetyOffset:
                case kAudioDevicePropertyIsHidden:
                case kAudioDevicePropertyZeroTimeStampPeriod:
                case kAudioDevicePropertyClockAlgorithm:
                case kAudioDevicePropertyClockIsStable:
                case kAudioDevicePropertyWantsControlsRestored:
                case kAudioDevicePropertyWantsStreamFormatsRestored:
                    *outDataSize = (UInt32)sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyNominalSampleRate:
                    *outDataSize = (UInt32)sizeof(Float64);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyAvailableNominalSampleRates:
                    *outDataSize = (UInt32)(kSupportedSampleRateCount * sizeof(AudioValueRange));
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyPreferredChannelsForStereo:
                    *outDataSize = 2U * (UInt32)sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyPreferredChannelLayout:
                    *outDataSize = (UInt32)offsetof(AudioChannelLayout, mChannelDescriptions);
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = (UInt32)sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *outDataSize = (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyIsActive:
                case kAudioStreamPropertyDirection:
                case kAudioStreamPropertyTerminalType:
                case kAudioStreamPropertyStartingChannel:
                case kAudioStreamPropertyLatency:
                    *outDataSize = (UInt32)sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    *outDataSize = (UInt32)sizeof(AudioStreamBasicDescription);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats:
                    *outDataSize = (UInt32)(kSupportedSampleRateCount * sizeof(AudioStreamRangedDescription));
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Volume_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = (UInt32)sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *outDataSize = (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                    *outDataSize = (UInt32)sizeof(UInt32);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyScalarValue:
                case kAudioLevelControlPropertyDecibelValue:
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                    *outDataSize = (UInt32)sizeof(Float32);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyDecibelRange:
                    *outDataSize = (UInt32)sizeof(AudioValueRange);
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Mute_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                    *outDataSize = (UInt32)sizeof(AudioClassID);
                    return kAudioHardwareNoError;
                case kAudioObjectPropertyOwner:
                    *outDataSize = (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                case kAudioBooleanControlPropertyValue:
                    *outDataSize = (UInt32)sizeof(UInt32);
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        default:
            return kAudioHardwareBadObjectError;
    }
}

static OSStatus WriteUInt32Property(UInt32 value, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    if (inDataSize < sizeof(UInt32)) {
        return kAudioHardwareBadPropertySizeError;
    }
    *(UInt32*)outData = value;
    *outDataSize = (UInt32)sizeof(UInt32);
    return kAudioHardwareNoError;
}

static OSStatus WriteCFStringProperty(CFStringRef str, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    if (inDataSize < sizeof(CFStringRef)) {
        return kAudioHardwareBadPropertySizeError;
    }
    CFRetain(str);
    *(CFStringRef*)outData = str;
    *outDataSize = (UInt32)sizeof(CFStringRef);
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_GetPropertyData(AudioServerPlugInDriverRef inDriver,
                                                         AudioObjectID inObjectID,
                                                         pid_t inClientProcessID,
                                                         const AudioObjectPropertyAddress* inAddress,
                                                         UInt32 inQualifierDataSize,
                                                         const void* inQualifierData,
                                                         UInt32 inDataSize,
                                                         UInt32* outDataSize,
                                                         void* outData) {
    if (inDriver != &gDriverInterfacePtr || inAddress == NULL || outDataSize == NULL || outData == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (!Driver_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) {
        return kAudioHardwareUnknownPropertyError;
    }

    switch (inObjectID) {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return WriteUInt32Property(kAudioObjectClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyClass:
                    return WriteUInt32Property(kAudioPlugInClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyOwner:
                    return WriteUInt32Property(kAudioObjectUnknown, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyManufacturer:
                    return WriteCFStringProperty(kDeviceManufacturer, inDataSize, outDataSize, outData);
                case kAudioPlugInPropertyBundleID:
                    return WriteCFStringProperty(kPlugInBundleID, inDataSize, outDataSize, outData);
                case kAudioPlugInPropertyResourceBundle:
                    return WriteCFStringProperty(kPlugInResourcePath, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyOwnedObjects:
                    if (!ObjectMatchesClassList(kObjectID_Device, inQualifierDataSize, inQualifierData)) {
                        *outDataSize = 0;
                        return kAudioHardwareNoError;
                    }
                    return WriteUInt32Property(kObjectID_Device, inDataSize, outDataSize, outData);
                case kAudioPlugInPropertyDeviceList:
                    return WriteUInt32Property(kObjectID_Device, inDataSize, outDataSize, outData);
                case kAudioPlugInPropertyTranslateUIDToDevice: {
                    if (inDataSize < sizeof(AudioObjectID)) {
                        return kAudioHardwareBadPropertySizeError;
                    }
                    AudioObjectID result = kAudioObjectUnknown;
                    if (inQualifierDataSize == sizeof(CFStringRef) && inQualifierData != NULL) {
                        CFStringRef uid = *(const CFStringRef*)inQualifierData;
                        if (uid != NULL && CFEqual(uid, kDeviceUID)) {
                            result = kObjectID_Device;
                        }
                    }
                    *(AudioObjectID*)outData = result;
                    *outDataSize = (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Device:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return WriteUInt32Property(kAudioObjectClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyClass:
                    return WriteUInt32Property(kAudioDeviceClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyOwner:
                    return WriteUInt32Property(kObjectID_PlugIn, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyModelName:
                    return WriteCFStringProperty(kDeviceName, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyManufacturer:
                    return WriteCFStringProperty(kDeviceManufacturer, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyDeviceUID:
                    return WriteCFStringProperty(kDeviceUID, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyModelUID:
                    return WriteCFStringProperty(kDeviceModelUID, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyTransportType:
                    return WriteUInt32Property(kAudioDeviceTransportTypeVirtual, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyRelatedDevices:
                    return WriteUInt32Property(kObjectID_Device, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyClockDomain:
                    return WriteUInt32Property(0U, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyDeviceIsAlive:
                    return WriteUInt32Property(1U, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyDeviceIsRunning: {
                    pthread_mutex_lock(&gStateMutex);
                    UInt32 running = (gIOCount > 0) ? 1U : 0U;
                    pthread_mutex_unlock(&gStateMutex);
                    return WriteUInt32Property(running, inDataSize, outDataSize, outData);
                }
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: {
                    UInt32 canBeDefault = (inAddress->mScope == kAudioObjectPropertyScopeInput) ? 1U : 0U;
                    return WriteUInt32Property(canBeDefault, inDataSize, outDataSize, outData);
                }
                case kAudioDevicePropertyLatency:
                    return WriteUInt32Property(0U, inDataSize, outDataSize, outData);
                case kAudioDevicePropertySafetyOffset:
                    return WriteUInt32Property(kSafetyOffsetFrames, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyIsHidden:
                    return WriteUInt32Property(0U, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyZeroTimeStampPeriod:
                    return WriteUInt32Property(kZeroTimeStampPeriod, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyClockAlgorithm:
                    return WriteUInt32Property(kAudioDeviceClockAlgorithmRaw, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyClockIsStable:
                    return WriteUInt32Property(1U, inDataSize, outDataSize, outData);
                case kAudioDevicePropertyWantsControlsRestored:
                case kAudioDevicePropertyWantsStreamFormatsRestored:
                    return WriteUInt32Property(0U, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyOwnedObjects: {
                    UInt32 maxCount = inDataSize / (UInt32)sizeof(AudioObjectID);
                    UInt32 total = CollectDeviceOwnedObjects(
                        inAddress->mScope, inQualifierDataSize, inQualifierData, NULL, 0);
                    UInt32 toWrite = (maxCount < total) ? maxCount : total;
                    CollectDeviceOwnedObjects(
                        inAddress->mScope, inQualifierDataSize, inQualifierData, (AudioObjectID*)outData, toWrite);
                    *outDataSize = toWrite * (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyStreams: {
                    UInt32 maxCount = inDataSize / (UInt32)sizeof(AudioObjectID);
                    AudioObjectID* outIDs = (AudioObjectID*)outData;
                    if (inAddress->mScope == kAudioObjectPropertyScopeGlobal) {
                        if (inDataSize < 2U * sizeof(AudioObjectID)) {
                            return kAudioHardwareBadPropertySizeError;
                        }
                        outIDs[0] = kObjectID_Stream_Input;
                        outIDs[1] = kObjectID_Stream_Output;
                        *outDataSize = 2U * (UInt32)sizeof(AudioObjectID);
                    } else if (inAddress->mScope == kAudioObjectPropertyScopeInput) {
                        if (maxCount < 1U) return kAudioHardwareBadPropertySizeError;
                        outIDs[0] = kObjectID_Stream_Input;
                        *outDataSize = (UInt32)sizeof(AudioObjectID);
                    } else {
                        if (maxCount < 1U) return kAudioHardwareBadPropertySizeError;
                        outIDs[0] = kObjectID_Stream_Output;
                        *outDataSize = (UInt32)sizeof(AudioObjectID);
                    }
                    return kAudioHardwareNoError;
                }
                case kAudioObjectPropertyControlList: {
                    if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                        *outDataSize = 0U;
                        return kAudioHardwareNoError;
                    }
                    if (inDataSize < 2U * sizeof(AudioObjectID)) {
                        return kAudioHardwareBadPropertySizeError;
                    }
                    AudioObjectID* outIDs = (AudioObjectID*)outData;
                    outIDs[0] = kObjectID_Volume_Input_Master;
                    outIDs[1] = kObjectID_Mute_Input_Master;
                    *outDataSize = 2U * (UInt32)sizeof(AudioObjectID);
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyNominalSampleRate:
                    if (inDataSize < sizeof(Float64)) {
                        return kAudioHardwareBadPropertySizeError;
                    }
                    *(Float64*)outData = atomic_load_explicit(&gSampleRate, memory_order_acquire);
                    *outDataSize = (UInt32)sizeof(Float64);
                    return kAudioHardwareNoError;
                case kAudioDevicePropertyAvailableNominalSampleRates: {
                    UInt32 maxCount = inDataSize / (UInt32)sizeof(AudioValueRange);
                    UInt32 toWrite = (maxCount < (UInt32)kSupportedSampleRateCount)
                        ? maxCount
                        : (UInt32)kSupportedSampleRateCount;
                    AudioValueRange* ranges = (AudioValueRange*)outData;
                    for (UInt32 i = 0; i < toWrite; ++i) {
                        ranges[i].mMinimum = kSupportedSampleRates[i];
                        ranges[i].mMaximum = kSupportedSampleRates[i];
                    }
                    *outDataSize = toWrite * (UInt32)sizeof(AudioValueRange);
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyPreferredChannelsForStereo: {
                    if (inDataSize < 2U * sizeof(UInt32)) {
                        return kAudioHardwareBadPropertySizeError;
                    }
                    UInt32* channels = (UInt32*)outData;
                    channels[0] = 1U;
                    channels[1] = 2U;
                    *outDataSize = 2U * (UInt32)sizeof(UInt32);
                    return kAudioHardwareNoError;
                }
                case kAudioDevicePropertyPreferredChannelLayout: {
                    UInt32 needed = (UInt32)offsetof(AudioChannelLayout, mChannelDescriptions);
                    if (inDataSize < needed) {
                        return kAudioHardwareBadPropertySizeError;
                    }
                    AudioChannelLayout* layout = (AudioChannelLayout*)outData;
                    memset(layout, 0, needed);
                    layout->mChannelLayoutTag = kAudioChannelLayoutTag_Stereo;
                    *outDataSize = needed;
                    return kAudioHardwareNoError;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return WriteUInt32Property(kAudioObjectClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyClass:
                    return WriteUInt32Property(kAudioStreamClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyOwner:
                    return WriteUInt32Property(kObjectID_Device, inDataSize, outDataSize, outData);
                case kAudioStreamPropertyIsActive:
                    return WriteUInt32Property(1U, inDataSize, outDataSize, outData);
                case kAudioStreamPropertyDirection:
                    return WriteUInt32Property(
                        (inObjectID == kObjectID_Stream_Input) ? 1U : 0U, inDataSize, outDataSize, outData);
                case kAudioStreamPropertyTerminalType:
                    return WriteUInt32Property(
                        (inObjectID == kObjectID_Stream_Input)
                            ? kAudioStreamTerminalTypeMicrophone
                            : kAudioStreamTerminalTypeSpeaker,
                        inDataSize,
                        outDataSize,
                        outData);
                case kAudioStreamPropertyStartingChannel:
                    return WriteUInt32Property(1U, inDataSize, outDataSize, outData);
                case kAudioStreamPropertyLatency:
                    return WriteUInt32Property(0U, inDataSize, outDataSize, outData);
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    if (inDataSize < sizeof(AudioStreamBasicDescription)) {
                        return kAudioHardwareBadPropertySizeError;
                    }
                    *(AudioStreamBasicDescription*)outData =
                        MakeStreamFormat(atomic_load_explicit(&gSampleRate, memory_order_acquire));
                    *outDataSize = (UInt32)sizeof(AudioStreamBasicDescription);
                    return kAudioHardwareNoError;
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats: {
                    UInt32 maxCount = inDataSize / (UInt32)sizeof(AudioStreamRangedDescription);
                    UInt32 toWrite = (maxCount < (UInt32)kSupportedSampleRateCount)
                        ? maxCount
                        : (UInt32)kSupportedSampleRateCount;
                    AudioStreamRangedDescription* descs = (AudioStreamRangedDescription*)outData;
                    for (UInt32 i = 0; i < toWrite; ++i) {
                        descs[i].mFormat = MakeStreamFormat(kSupportedSampleRates[i]);
                        descs[i].mSampleRateRange.mMinimum = kSupportedSampleRates[i];
                        descs[i].mSampleRateRange.mMaximum = kSupportedSampleRates[i];
                    }
                    *outDataSize = toWrite * (UInt32)sizeof(AudioStreamRangedDescription);
                    return kAudioHardwareNoError;
                }
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Volume_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return WriteUInt32Property(kAudioLevelControlClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyClass:
                    return WriteUInt32Property(kAudioVolumeControlClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyOwner:
                    return WriteUInt32Property(kObjectID_Device, inDataSize, outDataSize, outData);
                case kAudioControlPropertyScope:
                    return WriteUInt32Property(kAudioObjectPropertyScopeInput, inDataSize, outDataSize, outData);
                case kAudioControlPropertyElement:
                    return WriteUInt32Property(kAudioObjectPropertyElementMain, inDataSize, outDataSize, outData);
                case kAudioLevelControlPropertyScalarValue:
                    if (inDataSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
                    *(Float32*)outData = atomic_load_explicit(&gVolumeScalar, memory_order_acquire);
                    *outDataSize = (UInt32)sizeof(Float32);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyDecibelValue:
                    if (inDataSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
                    *(Float32*)outData =
                        ScalarToDecibels(atomic_load_explicit(&gVolumeScalar, memory_order_acquire));
                    *outDataSize = (UInt32)sizeof(Float32);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyDecibelRange: {
                    if (inDataSize < sizeof(AudioValueRange)) return kAudioHardwareBadPropertySizeError;
                    AudioValueRange* range = (AudioValueRange*)outData;
                    range->mMinimum = (Float64)kMinVolumeDB;
                    range->mMaximum = (Float64)kMaxVolumeDB;
                    *outDataSize = (UInt32)sizeof(AudioValueRange);
                    return kAudioHardwareNoError;
                }
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                    if (inDataSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
                    *(Float32*)outData = ScalarToDecibels(*(Float32*)outData);
                    *outDataSize = (UInt32)sizeof(Float32);
                    return kAudioHardwareNoError;
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                    if (inDataSize < sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
                    *(Float32*)outData = DecibelsToScalar(*(Float32*)outData);
                    *outDataSize = (UInt32)sizeof(Float32);
                    return kAudioHardwareNoError;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_Mute_Input_Master:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                    return WriteUInt32Property(kAudioBooleanControlClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyClass:
                    return WriteUInt32Property(kAudioMuteControlClassID, inDataSize, outDataSize, outData);
                case kAudioObjectPropertyOwner:
                    return WriteUInt32Property(kObjectID_Device, inDataSize, outDataSize, outData);
                case kAudioControlPropertyScope:
                    return WriteUInt32Property(kAudioObjectPropertyScopeInput, inDataSize, outDataSize, outData);
                case kAudioControlPropertyElement:
                    return WriteUInt32Property(kAudioObjectPropertyElementMain, inDataSize, outDataSize, outData);
                case kAudioBooleanControlPropertyValue:
                    return WriteUInt32Property(
                        atomic_load_explicit(&gMuted, memory_order_acquire) ? 1U : 0U,
                        inDataSize,
                        outDataSize,
                        outData);
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        default:
            return kAudioHardwareBadObjectError;
    }
}

static OSStatus STDMETHODCALLTYPE Driver_SetPropertyData(AudioServerPlugInDriverRef inDriver,
                                                         AudioObjectID inObjectID,
                                                         pid_t inClientProcessID,
                                                         const AudioObjectPropertyAddress* inAddress,
                                                         UInt32 inQualifierDataSize,
                                                         const void* inQualifierData,
                                                         UInt32 inDataSize,
                                                         const void* inData) {
    (void)inQualifierDataSize;
    (void)inQualifierData;
    if (inDriver != &gDriverInterfacePtr || inAddress == NULL || inData == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (!Driver_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) {
        return kAudioHardwareUnknownPropertyError;
    }

    switch (inObjectID) {
        case kObjectID_Device:
            if (inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
                if (inDataSize < sizeof(Float64)) {
                    return kAudioHardwareBadPropertySizeError;
                }
                return RequestOrApplySampleRate(*(const Float64*)inData);
            }
            return kAudioHardwareUnsupportedOperationError;

        case kObjectID_Stream_Input:
        case kObjectID_Stream_Output:
            if (inAddress->mSelector == kAudioStreamPropertyVirtualFormat ||
                inAddress->mSelector == kAudioStreamPropertyPhysicalFormat) {
                if (inDataSize < sizeof(AudioStreamBasicDescription)) {
                    return kAudioHardwareBadPropertySizeError;
                }
                Float64 normalizedRate = 48000.0;
                if (!IsValidStreamFormat((const AudioStreamBasicDescription*)inData, &normalizedRate)) {
                    return kAudioDeviceUnsupportedFormatError;
                }
                return RequestOrApplySampleRate(normalizedRate);
            }
            return kAudioHardwareUnsupportedOperationError;

        case kObjectID_Volume_Input_Master:
            if (inAddress->mSelector == kAudioLevelControlPropertyScalarValue) {
                if (inDataSize < sizeof(Float32)) {
                    return kAudioHardwareBadPropertySizeError;
                }
                SetVolumeFromScalar(*(const Float32*)inData);
                const AudioObjectPropertyAddress changed[] = {
                    { kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
                    { kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain }
                };
                NotifyPropertiesChanged(kObjectID_Volume_Input_Master, 2, changed);
                return kAudioHardwareNoError;
            }
            if (inAddress->mSelector == kAudioLevelControlPropertyDecibelValue) {
                if (inDataSize < sizeof(Float32)) {
                    return kAudioHardwareBadPropertySizeError;
                }
                SetVolumeFromScalar(DecibelsToScalar(*(const Float32*)inData));
                const AudioObjectPropertyAddress changed[] = {
                    { kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
                    { kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain }
                };
                NotifyPropertiesChanged(kObjectID_Volume_Input_Master, 2, changed);
                return kAudioHardwareNoError;
            }
            return kAudioHardwareUnsupportedOperationError;

        case kObjectID_Mute_Input_Master:
            if (inAddress->mSelector == kAudioBooleanControlPropertyValue) {
                if (inDataSize < sizeof(UInt32)) {
                    return kAudioHardwareBadPropertySizeError;
                }
                uint32_t muted = (*(const UInt32*)inData != 0U) ? 1U : 0U;
                atomic_store_explicit(&gMuted, muted, memory_order_release);
                const AudioObjectPropertyAddress changed[] = {
                    { kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain }
                };
                NotifyPropertiesChanged(kObjectID_Mute_Input_Master, 1, changed);
                return kAudioHardwareNoError;
            }
            return kAudioHardwareUnsupportedOperationError;

        default:
            return kAudioHardwareUnsupportedOperationError;
    }
}

//==================================================================================================
// Real-Time IO Operations
//==================================================================================================

static OSStatus STDMETHODCALLTYPE Driver_StartIO(AudioServerPlugInDriverRef inDriver,
                                                 AudioObjectID inDeviceObjectID,
                                                 UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != &gDriverInterfacePtr) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    pthread_mutex_lock(&gStateMutex);
    if (gIOCount == 0) {
        ResetRingBufferState();
        UpdateHostTicksPerFrame(atomic_load_explicit(&gSampleRate, memory_order_acquire));
        atomic_store_explicit(&gAnchorHostTime, mach_absolute_time(), memory_order_release);
        atomic_fetch_add_explicit(&gClockSeed, 1ULL, memory_order_acq_rel);
    }
    gIOCount += 1;
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_StopIO(AudioServerPlugInDriverRef inDriver,
                                                AudioObjectID inDeviceObjectID,
                                                UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != &gDriverInterfacePtr) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    pthread_mutex_lock(&gStateMutex);
    if (gIOCount > 0) {
        gIOCount -= 1;
        if (gIOCount == 0) {
            ResetRingBufferState();
        }
    }
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver,
                                                          AudioObjectID inDeviceObjectID,
                                                          UInt32 inClientID,
                                                          Float64* outSampleTime,
                                                          UInt64* outHostTime,
                                                          UInt64* outSeed) {
    (void)inClientID;
    if (inDriver != &gDriverInterfacePtr || outSampleTime == NULL || outHostTime == NULL || outSeed == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    uint64_t anchor = atomic_load_explicit(&gAnchorHostTime, memory_order_acquire);
    double ticksPerFrame = atomic_load_explicit(&gHostTicksPerFrame, memory_order_acquire);
    uint64_t seed = atomic_load_explicit(&gClockSeed, memory_order_acquire);

    uint64_t now = mach_absolute_time();
    uint64_t elapsedTicks = (now >= anchor) ? (now - anchor) : 0ULL;
    uint64_t elapsedFrames = (ticksPerFrame > 0.0) ? (uint64_t)((double)elapsedTicks / ticksPerFrame) : 0ULL;
    uint64_t periodIndex = elapsedFrames / (uint64_t)kZeroTimeStampPeriod;
    uint64_t zeroSampleFrames = periodIndex * (uint64_t)kZeroTimeStampPeriod;

    *outSampleTime = (Float64)zeroSampleFrames;
    *outHostTime = anchor + (uint64_t)((double)zeroSampleFrames * ticksPerFrame);
    *outSeed = seed;
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_WillDoIOOperation(AudioServerPlugInDriverRef inDriver,
                                                           AudioObjectID inDeviceObjectID,
                                                           UInt32 inClientID,
                                                           UInt32 inOperationID,
                                                           Boolean* outWillDo,
                                                           Boolean* outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != &gDriverInterfacePtr || outWillDo == NULL || outWillDoInPlace == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    *outWillDoInPlace = true;
    switch (inOperationID) {
        case kAudioServerPlugInIOOperationWriteMix:
        case kAudioServerPlugInIOOperationReadInput:
            *outWillDo = true;
            break;
        default:
            *outWillDo = false;
            break;
    }
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_BeginIOOperation(AudioServerPlugInDriverRef inDriver,
                                                          AudioObjectID inDeviceObjectID,
                                                          UInt32 inClientID,
                                                          UInt32 inOperationID,
                                                          UInt32 inIOBufferFrameSize,
                                                          const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inClientID;
    (void)inOperationID;
    (void)inIOBufferFrameSize;
    (void)inIOCycleInfo;
    if (inDriver != &gDriverInterfacePtr) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_DoIOOperation(AudioServerPlugInDriverRef inDriver,
                                                       AudioObjectID inDeviceObjectID,
                                                       AudioObjectID inStreamObjectID,
                                                       UInt32 inClientID,
                                                       UInt32 inOperationID,
                                                       UInt32 inIOBufferFrameSize,
                                                       const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
                                                       void* ioMainBuffer,
                                                       void* ioSecondaryBuffer) {
    (void)inStreamObjectID;
    (void)inClientID;
    (void)ioSecondaryBuffer;
    if (inDriver != &gDriverInterfacePtr || inIOCycleInfo == NULL || ioMainBuffer == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }

    if (inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        if (inIOCycleInfo->mOutputTime.mSampleTime < 0.0 || inIOBufferFrameSize == 0U) {
            return kAudioHardwareNoError;
        }
        uint64_t start = (uint64_t)inIOCycleInfo->mOutputTime.mSampleTime;
        uint64_t prevEnd = atomic_load_explicit(&gValidEnd, memory_order_relaxed);
        uint64_t end = start + (uint64_t)inIOBufferFrameSize;
        uint64_t newValidStart = (end > (uint64_t)(kRingBufferFrames - kRingSafetyMargin))
            ? (end - (uint64_t)(kRingBufferFrames - kRingSafetyMargin))
            : 0ULL;

        // Advance valid start before overwriting ring slots that wrap past the safety margin.
        uint64_t curValidStart = atomic_load_explicit(&gValidStart, memory_order_relaxed);
        if (newValidStart > curValidStart) {
            atomic_store_explicit(&gValidStart, newValidStart, memory_order_release);
        }

        if (start > prevEnd) {
            uint64_t gap = start - prevEnd;
            uint64_t zeroCount = (gap < kRingBufferFrames) ? gap : kRingBufferFrames;
            uint64_t zeroStart = (gap < kRingBufferFrames) ? prevEnd : (start - kRingBufferFrames);
            for (uint64_t i = 0; i < zeroCount; ++i) {
                uint64_t idx = (zeroStart + i) & kRingBufferMask;
                gRingBuffer[idx * kRingBufferChannels] = 0.0f;
                gRingBuffer[idx * kRingBufferChannels + 1U] = 0.0f;
            }
        }

        const float* src = (const float*)ioMainBuffer;
        for (UInt32 i = 0; i < inIOBufferFrameSize; ++i) {
            uint64_t idx = (start + (uint64_t)i) & kRingBufferMask;
            gRingBuffer[idx * kRingBufferChannels] = src[i * kRingBufferChannels];
            gRingBuffer[idx * kRingBufferChannels + 1U] = src[i * kRingBufferChannels + 1U];
        }

        atomic_store_explicit(&gValidEnd, end, memory_order_release);
        return kAudioHardwareNoError;
    }

    if (inOperationID == kAudioServerPlugInIOOperationReadInput) {
        float* dst = (float*)ioMainBuffer;
        if (inIOCycleInfo->mInputTime.mSampleTime < 0.0) {
            memset(dst, 0, (size_t)inIOBufferFrameSize * kRingBufferChannels * sizeof(float));
            return kAudioHardwareNoError;
        }
        uint64_t validEnd = atomic_load_explicit(&gValidEnd, memory_order_acquire);
        uint64_t validStart = atomic_load_explicit(&gValidStart, memory_order_acquire);
        bool muted = atomic_load_explicit(&gMuted, memory_order_acquire) != 0U;
        float gain = atomic_load_explicit(&gVolumeGain, memory_order_acquire);
        uint64_t baseSample = (uint64_t)inIOCycleInfo->mInputTime.mSampleTime;

        for (UInt32 i = 0; i < inIOBufferFrameSize; ++i) {
            uint64_t ts = baseSample + (uint64_t)i;
            if (!muted && ts >= validStart && ts < validEnd) {
                uint64_t idx = ts & kRingBufferMask;
                dst[i * kRingBufferChannels] = gRingBuffer[idx * kRingBufferChannels] * gain;
                dst[i * kRingBufferChannels + 1U] = gRingBuffer[idx * kRingBufferChannels + 1U] * gain;
            } else {
                dst[i * kRingBufferChannels] = 0.0f;
                dst[i * kRingBufferChannels + 1U] = 0.0f;
            }
        }
        return kAudioHardwareNoError;
    }

    return kAudioHardwareNoError;
}

static OSStatus STDMETHODCALLTYPE Driver_EndIOOperation(AudioServerPlugInDriverRef inDriver,
                                                        AudioObjectID inDeviceObjectID,
                                                        UInt32 inClientID,
                                                        UInt32 inOperationID,
                                                        UInt32 inIOBufferFrameSize,
                                                        const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inClientID;
    (void)inOperationID;
    (void)inIOBufferFrameSize;
    (void)inIOCycleInfo;
    if (inDriver != &gDriverInterfacePtr) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inDeviceObjectID != kObjectID_Device) {
        return kAudioHardwareBadDeviceError;
    }
    return kAudioHardwareNoError;
}
