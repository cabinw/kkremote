#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ASSERT_TRUE(cond)                                                                      \
    do {                                                                                       \
        if (!(cond)) {                                                                         \
            fprintf(stderr, "Assertion failed at %s:%d: %s\n", __FILE__, __LINE__, #cond);     \
            return 1;                                                                          \
        }                                                                                      \
    } while (0)

#define ASSERT_EQ_STATUS(expr)                                                                 \
    do {                                                                                       \
        OSStatus _st = (expr);                                                                 \
        if (_st != kAudioHardwareNoError) {                                                    \
            fprintf(stderr, "OSStatus error %d at %s:%d: %s\n", (int)_st, __FILE__, __LINE__,  \
                    #expr);                                                                    \
            return 1;                                                                          \
        }                                                                                      \
    } while (0)

typedef void* (*CreateDriverFn)(CFAllocatorRef, CFUUIDRef);

static AudioServerPlugInDriverRef gDriver = NULL;
static uint32_t gPropertyChangedCount = 0;

static OSStatus Host_PropertiesChanged(AudioServerPlugInHostRef inHost,
                                       AudioObjectID inObjectID,
                                       UInt32 inNumberAddresses,
                                       const AudioObjectPropertyAddress* inAddresses) {
    (void)inHost;
    (void)inObjectID;
    (void)inNumberAddresses;
    (void)inAddresses;
    gPropertyChangedCount += 1;
    return kAudioHardwareNoError;
}

static OSStatus Host_CopyFromStorage(AudioServerPlugInHostRef inHost,
                                     CFStringRef inKey,
                                     CFPropertyListRef* outData) {
    (void)inHost;
    (void)inKey;
    if (outData != NULL) {
        *outData = NULL;
    }
    return kAudioHardwareNoError;
}

static OSStatus Host_WriteToStorage(AudioServerPlugInHostRef inHost,
                                    CFStringRef inKey,
                                    CFPropertyListRef inData) {
    (void)inHost;
    (void)inKey;
    (void)inData;
    return kAudioHardwareNoError;
}

static OSStatus Host_DeleteFromStorage(AudioServerPlugInHostRef inHost, CFStringRef inKey) {
    (void)inHost;
    (void)inKey;
    return kAudioHardwareNoError;
}

static OSStatus Host_RequestDeviceConfigurationChange(AudioServerPlugInHostRef inHost,
                                                      AudioObjectID inDeviceObjectID,
                                                      UInt64 inChangeAction,
                                                      void* inChangeInfo) {
    (void)inHost;
    if (gDriver == NULL || (*gDriver)->PerformDeviceConfigurationChange == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    return (*gDriver)->PerformDeviceConfigurationChange(
        gDriver, inDeviceObjectID, inChangeAction, inChangeInfo);
}

static const AudioServerPlugInHostInterface gTestHost = {
    .PropertiesChanged = Host_PropertiesChanged,
    .CopyFromStorage = Host_CopyFromStorage,
    .WriteToStorage = Host_WriteToStorage,
    .DeleteFromStorage = Host_DeleteFromStorage,
    .RequestDeviceConfigurationChange = Host_RequestDeviceConfigurationChange
};

static OSStatus GetUInt32Prop(AudioServerPlugInDriverRef driver,
                              AudioObjectID obj,
                              AudioObjectPropertySelector sel,
                              AudioObjectPropertyScope scope,
                              UInt32* outVal) {
    AudioObjectPropertyAddress addr = { sel, scope, kAudioObjectPropertyElementMain };
    if (!(*driver)->HasProperty(driver, obj, 0, &addr)) {
        return kAudioHardwareUnknownPropertyError;
    }
    UInt32 size = sizeof(UInt32);
    return (*driver)->GetPropertyData(driver, obj, 0, &addr, 0, NULL, sizeof(UInt32), &size, outVal);
}

static OSStatus GetFloat64Prop(AudioServerPlugInDriverRef driver,
                               AudioObjectID obj,
                               AudioObjectPropertySelector sel,
                               AudioObjectPropertyScope scope,
                               Float64* outVal) {
    AudioObjectPropertyAddress addr = { sel, scope, kAudioObjectPropertyElementMain };
    if (!(*driver)->HasProperty(driver, obj, 0, &addr)) {
        return kAudioHardwareUnknownPropertyError;
    }
    UInt32 size = sizeof(Float64);
    return (*driver)->GetPropertyData(driver, obj, 0, &addr, 0, NULL, sizeof(Float64), &size, outVal);
}

static OSStatus GetFloat32Prop(AudioServerPlugInDriverRef driver,
                               AudioObjectID obj,
                               AudioObjectPropertySelector sel,
                               AudioObjectPropertyScope scope,
                               Float32* outVal) {
    AudioObjectPropertyAddress addr = { sel, scope, kAudioObjectPropertyElementMain };
    if (!(*driver)->HasProperty(driver, obj, 0, &addr)) {
        return kAudioHardwareUnknownPropertyError;
    }
    UInt32 size = sizeof(Float32);
    return (*driver)->GetPropertyData(driver, obj, 0, &addr, 0, NULL, sizeof(Float32), &size, outVal);
}

static OSStatus GetCFStringProp(AudioServerPlugInDriverRef driver,
                                AudioObjectID obj,
                                AudioObjectPropertySelector sel,
                                AudioObjectPropertyScope scope,
                                CFStringRef* outStr) {
    AudioObjectPropertyAddress addr = { sel, scope, kAudioObjectPropertyElementMain };
    if (!(*driver)->HasProperty(driver, obj, 0, &addr)) {
        return kAudioHardwareUnknownPropertyError;
    }
    UInt32 size = sizeof(CFStringRef);
    return (*driver)->GetPropertyData(
        driver, obj, 0, &addr, 0, NULL, sizeof(CFStringRef), &size, outStr);
}

static float SineSample(uint64_t frameIndex, uint32_t channel, double sampleRate) {
    double phase = 2.0 * M_PI * 440.0 * (double)frameIndex / sampleRate;
    double amp = (channel == 0) ? 0.5 : 0.25;
    return (float)(amp * sin(phase));
}

int main(void) {
    const char* driverPath = ".build/KKRemoteMicrophone.driver/Contents/MacOS/KKRemoteMicrophone";
    void* handle = dlopen(driverPath, RTLD_NOW);
    if (handle == NULL) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 1;
    }

    CreateDriverFn createFn = (CreateDriverFn)dlsym(handle, "KKRemoteMicrophone_Create");
    ASSERT_TRUE(createFn != NULL);

    ASSERT_TRUE(createFn(NULL, NULL) == NULL);
    gDriver = (AudioServerPlugInDriverRef)createFn(NULL, kAudioServerPlugInTypeUUID);
    ASSERT_TRUE(gDriver != NULL);
    ASSERT_TRUE(*gDriver != NULL);

    // COM IUnknown checks
    void* queried = NULL;
    HRESULT hr = (*gDriver)->QueryInterface(
        gDriver, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &queried);
    ASSERT_TRUE(hr == S_OK && queried == gDriver);
    ASSERT_TRUE((*gDriver)->Release(gDriver) >= 1);

    CFUUIDRef bogusUUID = CFUUIDGetConstantUUIDWithBytes(
        NULL, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x00);
    queried = (void*)0x1234;
    hr = (*gDriver)->QueryInterface(gDriver, CFUUIDGetUUIDBytes(bogusUUID), &queried);
    ASSERT_TRUE(hr == E_NOINTERFACE && queried == NULL);

    ASSERT_EQ_STATUS((*gDriver)->Initialize(gDriver, &gTestHost));

    // PlugIn properties
    CFStringRef strVal = NULL;
    ASSERT_EQ_STATUS(GetCFStringProp(
        gDriver, kAudioObjectPlugInObject, kAudioPlugInPropertyResourceBundle, kAudioObjectPropertyScopeGlobal, &strVal));
    ASSERT_TRUE(CFEqual(strVal, CFSTR("")));
    CFRelease(strVal);

    AudioObjectPropertyAddress devListAddr = {
        kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    UInt32 propSize = 0;
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyDataSize(
        gDriver, kAudioObjectPlugInObject, 0, &devListAddr, 0, NULL, &propSize));
    ASSERT_TRUE(propSize == sizeof(AudioObjectID));
    AudioObjectID deviceList[2] = {0, 0};
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, kAudioObjectPlugInObject, 0, &devListAddr, 0, NULL, sizeof(deviceList), &propSize, deviceList));
    ASSERT_TRUE(propSize == sizeof(AudioObjectID));
    ASSERT_TRUE(deviceList[0] == 2);

    AudioObjectPropertyAddress translateAddr = {
        kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    CFStringRef targetUID = CFSTR("com.cabinw.kkremote.microphone.device");
    AudioObjectID translatedID = kAudioObjectUnknown;
    propSize = sizeof(translatedID);
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, kAudioObjectPlugInObject, 0, &translateAddr, sizeof(CFStringRef), &targetUID, sizeof(translatedID), &propSize, &translatedID));
    ASSERT_TRUE(translatedID == 2);

    CFStringRef bogusUID = CFSTR("com.cabinw.kkremote.nonexistent");
    translatedID = 99;
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, kAudioObjectPlugInObject, 0, &translateAddr, sizeof(CFStringRef), &bogusUID, sizeof(translatedID), &propSize, &translatedID));
    ASSERT_TRUE(translatedID == kAudioObjectUnknown);

    // Device metadata & default capability
    ASSERT_EQ_STATUS(GetCFStringProp(
        gDriver, 2, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, &strVal));
    ASSERT_TRUE(CFEqual(strVal, CFSTR("KKRemote Microphone")));
    CFRelease(strVal);

    ASSERT_EQ_STATUS(GetCFStringProp(
        gDriver, 2, kAudioObjectPropertyManufacturer, kAudioObjectPropertyScopeGlobal, &strVal));
    ASSERT_TRUE(CFEqual(strVal, CFSTR("KKRemote")));
    CFRelease(strVal);

    ASSERT_EQ_STATUS(GetCFStringProp(
        gDriver, 2, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, &strVal));
    ASSERT_TRUE(CFEqual(strVal, CFSTR("com.cabinw.kkremote.microphone.device")));
    CFRelease(strVal);

    ASSERT_EQ_STATUS(GetCFStringProp(
        gDriver, 2, kAudioDevicePropertyModelUID, kAudioObjectPropertyScopeGlobal, &strVal));
    ASSERT_TRUE(CFEqual(strVal, CFSTR("com.cabinw.kkremote.microphone.model")));
    CFRelease(strVal);

    UInt32 u32 = 0;
    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 2, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == kAudioDeviceTransportTypeVirtual);

    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 2, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput, &u32));
    ASSERT_TRUE(u32 == 1);
    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 2, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput, &u32));
    ASSERT_TRUE(u32 == 0);

    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 2, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeInput, &u32));
    ASSERT_TRUE(u32 == 1);
    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 2, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeOutput, &u32));
    ASSERT_TRUE(u32 == 0);

    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 2, kAudioDevicePropertyZeroTimeStampPeriod, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == 16384);
    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 2, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == 64);

    // Streams & controls
    AudioObjectPropertyAddress streamsGlobal = {
        kAudioDevicePropertyStreams, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    AudioObjectID streamIDs[4] = {0};
    propSize = sizeof(streamIDs);
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, 2, 0, &streamsGlobal, 0, NULL, sizeof(streamIDs), &propSize, streamIDs));
    ASSERT_TRUE(propSize == 2 * sizeof(AudioObjectID));
    ASSERT_TRUE(streamIDs[0] == 3 && streamIDs[1] == 4);

    AudioObjectPropertyAddress streamsInput = {
        kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain
    };
    propSize = sizeof(streamIDs);
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, 2, 0, &streamsInput, 0, NULL, sizeof(streamIDs), &propSize, streamIDs));
    ASSERT_TRUE(propSize == sizeof(AudioObjectID) && streamIDs[0] == 3);

    AudioObjectPropertyAddress streamsOutput = {
        kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain
    };
    propSize = sizeof(streamIDs);
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, 2, 0, &streamsOutput, 0, NULL, sizeof(streamIDs), &propSize, streamIDs));
    ASSERT_TRUE(propSize == sizeof(AudioObjectID) && streamIDs[0] == 4);

    AudioObjectPropertyAddress controlsAddr = {
        kAudioObjectPropertyControlList, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain
    };
    AudioObjectID controlIDs[4] = {0};
    propSize = sizeof(controlIDs);
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, 2, 0, &controlsAddr, 0, NULL, sizeof(controlIDs), &propSize, controlIDs));
    ASSERT_TRUE(propSize == 2 * sizeof(AudioObjectID));
    ASSERT_TRUE(controlIDs[0] == 5 && controlIDs[1] == 6);

    // Stream properties & format
    ASSERT_EQ_STATUS(GetUInt32Prop(gDriver, 3, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == 1);
    ASSERT_EQ_STATUS(GetUInt32Prop(gDriver, 3, kAudioStreamPropertyTerminalType, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == kAudioStreamTerminalTypeMicrophone);
    ASSERT_EQ_STATUS(GetUInt32Prop(gDriver, 3, kAudioStreamPropertyStartingChannel, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == 1);

    ASSERT_EQ_STATUS(GetUInt32Prop(gDriver, 4, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == 0);
    ASSERT_EQ_STATUS(GetUInt32Prop(gDriver, 4, kAudioStreamPropertyTerminalType, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == kAudioStreamTerminalTypeSpeaker);
    ASSERT_EQ_STATUS(GetUInt32Prop(gDriver, 4, kAudioStreamPropertyStartingChannel, kAudioObjectPropertyScopeGlobal, &u32));
    ASSERT_TRUE(u32 == 1);

    AudioObjectPropertyAddress vfmtAddr = {
        kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    AudioStreamBasicDescription fmt;
    propSize = sizeof(fmt);
    ASSERT_EQ_STATUS((*gDriver)->GetPropertyData(
        gDriver, 3, 0, &vfmtAddr, 0, NULL, sizeof(fmt), &propSize, &fmt));
    ASSERT_TRUE(fmt.mSampleRate == 48000.0);
    ASSERT_TRUE(fmt.mFormatID == kAudioFormatLinearPCM);
    ASSERT_TRUE(fmt.mFormatFlags == (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked));
    ASSERT_TRUE(fmt.mBitsPerChannel == 32);
    ASSERT_TRUE(fmt.mChannelsPerFrame == 2);
    ASSERT_TRUE(fmt.mBytesPerFrame == 8);
    ASSERT_TRUE(fmt.mFramesPerPacket == 1);
    ASSERT_TRUE(fmt.mBytesPerPacket == 8);

    // Sample rate switch & restore
    Float64 sampleRate = 0.0;
    ASSERT_EQ_STATUS(GetFloat64Prop(
        gDriver, 2, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &sampleRate));
    ASSERT_TRUE(sampleRate == 48000.0);

    AudioObjectPropertyAddress srAddr = {
        kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    Float64 newRate = 44100.0;
    ASSERT_EQ_STATUS((*gDriver)->SetPropertyData(
        gDriver, 2, 0, &srAddr, 0, NULL, sizeof(newRate), &newRate));
    ASSERT_EQ_STATUS(GetFloat64Prop(
        gDriver, 2, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &sampleRate));
    ASSERT_TRUE(sampleRate == 44100.0);

    newRate = 48000.0;
    ASSERT_EQ_STATUS((*gDriver)->SetPropertyData(
        gDriver, 2, 0, &srAddr, 0, NULL, sizeof(newRate), &newRate));
    ASSERT_EQ_STATUS(GetFloat64Prop(
        gDriver, 2, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &sampleRate));
    ASSERT_TRUE(sampleRate == 48000.0);

    // Volume & Mute defaults
    Float32 volScalar = 0.0f;
    Float32 volDB = -96.0f;
    ASSERT_EQ_STATUS(GetFloat32Prop(
        gDriver, 5, kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeInput, &volScalar));
    ASSERT_TRUE(fabsf(volScalar - 1.0f) < 1e-6f);
    ASSERT_EQ_STATUS(GetFloat32Prop(
        gDriver, 5, kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeInput, &volDB));
    ASSERT_TRUE(fabsf(volDB - 0.0f) < 1e-6f);

    ASSERT_EQ_STATUS(GetUInt32Prop(
        gDriver, 6, kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeInput, &u32));
    ASSERT_TRUE(u32 == 0);

    // IO Lifecycle & Ring Buffer Tests
    AudioServerPlugInClientInfo client = {
        .mClientID = 42,
        .mProcessID = 1234,
        .mIsNativeEndian = true,
        .mBundleID = CFSTR("com.cabinw.kkremote.test")
    };
    ASSERT_EQ_STATUS((*gDriver)->AddDeviceClient(gDriver, 2, &client));

    Boolean willDo = false;
    Boolean willDoInPlace = false;
    ASSERT_EQ_STATUS((*gDriver)->WillDoIOOperation(
        gDriver, 2, 42, kAudioServerPlugInIOOperationWriteMix, &willDo, &willDoInPlace));
    ASSERT_TRUE(willDo && willDoInPlace);
    ASSERT_EQ_STATUS((*gDriver)->WillDoIOOperation(
        gDriver, 2, 42, kAudioServerPlugInIOOperationReadInput, &willDo, &willDoInPlace));
    ASSERT_TRUE(willDo && willDoInPlace);
    ASSERT_EQ_STATUS((*gDriver)->WillDoIOOperation(
        gDriver, 2, 42, kAudioServerPlugInIOOperationProcessInput, &willDo, &willDoInPlace));
    ASSERT_TRUE(!willDo);

    ASSERT_EQ_STATUS((*gDriver)->StartIO(gDriver, 2, 42));

    Float64 zeroSampleTime = -1.0;
    UInt64 zeroHostTime = 0;
    UInt64 zeroSeed = 0;
    ASSERT_EQ_STATUS((*gDriver)->GetZeroTimeStamp(
        gDriver, 2, 42, &zeroSampleTime, &zeroHostTime, &zeroSeed));
    ASSERT_TRUE(zeroSampleTime >= 0.0 && zeroHostTime > 0 && zeroSeed >= 1);

    // Write 10 blocks of 480 frames = 4800 frames of 440 Hz stereo sine wave
    float writeBuf[480 * 2];
    AudioServerPlugInIOCycleInfo cycle;
    memset(&cycle, 0, sizeof(cycle));
    for (uint32_t block = 0; block < 10; ++block) {
        uint64_t baseFrame = (uint64_t)block * 480ULL;
        for (uint32_t i = 0; i < 480; ++i) {
            writeBuf[i * 2] = SineSample(baseFrame + i, 0, 48000.0);
            writeBuf[i * 2 + 1] = SineSample(baseFrame + i, 1, 48000.0);
        }
        cycle.mIOCycleCounter = block + 1;
        cycle.mNominalIOBufferFrameSize = 480;
        cycle.mOutputTime.mSampleTime = (Float64)baseFrame;
        ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
            gDriver, 2, 4, 42, kAudioServerPlugInIOOperationWriteMix, 480, &cycle, writeBuf, NULL));
    }

    // Read back in 512-frame blocks (9 blocks = 4608 frames) and verify exact match
    float readBuf[512 * 2];
    for (uint32_t block = 0; block < 9; ++block) {
        uint64_t baseFrame = (uint64_t)block * 512ULL;
        memset(readBuf, 0, sizeof(readBuf));
        cycle.mIOCycleCounter = block + 1;
        cycle.mNominalIOBufferFrameSize = 512;
        cycle.mInputTime.mSampleTime = (Float64)baseFrame;
        ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
            gDriver, 2, 3, 42, kAudioServerPlugInIOOperationReadInput, 512, &cycle, readBuf, NULL));
        for (uint32_t i = 0; i < 512; ++i) {
            float expL = SineSample(baseFrame + i, 0, 48000.0);
            float expR = SineSample(baseFrame + i, 1, 48000.0);
            ASSERT_TRUE(fabsf(readBuf[i * 2] - expL) < 1e-6f);
            ASSERT_TRUE(fabsf(readBuf[i * 2 + 1] - expR) < 1e-6f);
        }
    }

    // Test Mute -> silence
    AudioObjectPropertyAddress muteAddr = {
        kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain
    };
    UInt32 muteVal = 1;
    ASSERT_EQ_STATUS((*gDriver)->SetPropertyData(
        gDriver, 6, 0, &muteAddr, 0, NULL, sizeof(muteVal), &muteVal));
    cycle.mInputTime.mSampleTime = 0.0;
    ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
        gDriver, 2, 3, 42, kAudioServerPlugInIOOperationReadInput, 512, &cycle, readBuf, NULL));
    for (uint32_t i = 0; i < 512 * 2; ++i) {
        ASSERT_TRUE(fabsf(readBuf[i]) < 1e-7f);
    }
    muteVal = 0;
    ASSERT_EQ_STATUS((*gDriver)->SetPropertyData(
        gDriver, 6, 0, &muteAddr, 0, NULL, sizeof(muteVal), &muteVal));

    // Test underrun gap -> silence (both past validEnd and zeroed gap after jump)
    cycle.mInputTime.mSampleTime = 10000.0;
    ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
        gDriver, 2, 3, 42, kAudioServerPlugInIOOperationReadInput, 512, &cycle, readBuf, NULL));
    for (uint32_t i = 0; i < 512 * 2; ++i) {
        ASSERT_TRUE(fabsf(readBuf[i]) < 1e-7f);
    }

    for (uint32_t i = 0; i < 480; ++i) {
        writeBuf[i * 2] = SineSample(6000ULL + i, 0, 48000.0);
        writeBuf[i * 2 + 1] = SineSample(6000ULL + i, 1, 48000.0);
    }
    cycle.mOutputTime.mSampleTime = 6000.0;
    ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
        gDriver, 2, 4, 42, kAudioServerPlugInIOOperationWriteMix, 480, &cycle, writeBuf, NULL));

    // Gap [4800, 5312) should be zeroed silence
    cycle.mInputTime.mSampleTime = 4800.0;
    ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
        gDriver, 2, 3, 42, kAudioServerPlugInIOOperationReadInput, 512, &cycle, readBuf, NULL));
    for (uint32_t i = 0; i < 512 * 2; ++i) {
        ASSERT_TRUE(fabsf(readBuf[i]) < 1e-7f);
    }

    // [6000, 6480) should match newly written sine wave
    cycle.mInputTime.mSampleTime = 6000.0;
    ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
        gDriver, 2, 3, 42, kAudioServerPlugInIOOperationReadInput, 480, &cycle, readBuf, NULL));
    for (uint32_t i = 0; i < 480; ++i) {
        float expL = SineSample(6000ULL + i, 0, 48000.0);
        float expR = SineSample(6000ULL + i, 1, 48000.0);
        ASSERT_TRUE(fabsf(readBuf[i * 2] - expL) < 1e-6f);
        ASSERT_TRUE(fabsf(readBuf[i * 2 + 1] - expR) < 1e-6f);
    }

    // Test StopIO clears buffer -> silence
    ASSERT_EQ_STATUS((*gDriver)->StopIO(gDriver, 2, 42));
    cycle.mInputTime.mSampleTime = 6000.0;
    ASSERT_EQ_STATUS((*gDriver)->DoIOOperation(
        gDriver, 2, 3, 42, kAudioServerPlugInIOOperationReadInput, 480, &cycle, readBuf, NULL));
    for (uint32_t i = 0; i < 480 * 2; ++i) {
        ASSERT_TRUE(fabsf(readBuf[i]) < 1e-7f);
    }

    ASSERT_EQ_STATUS((*gDriver)->RemoveDeviceClient(gDriver, 2, &client));
    (*gDriver)->Release(gDriver);
    dlclose(handle);

    printf("VIRTUAL_MIC_TESTS_PASSED\n");
    return 0;
}
