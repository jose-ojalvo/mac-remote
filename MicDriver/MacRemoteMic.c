// Mac Remote virtual microphone.
//
// An audio device with an output and an input tied together: what Mac Remote plays on
// the output (the voice coming from the iPhone) comes out of the input, which is what apps
// (Teams, Zoom…) pick as the «Mac Remote (iPhone)» microphone.
//
// The output can't be a default device, so it doesn't show up in Settings → Sound →
// Output: nobody picks it by accident.
//
// Runs inside coreaudiod: a crash here leaves the Mac without sound. Everything validates sizes,
// doesn't allocate memory on the audio thread and doesn't block.

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

// MARK: - Constants

enum {
    kObjectPlugIn = kAudioObjectPlugInObject, // 1
    kObjectDevice = 2,
    kObjectInputStream = 3,
    kObjectOutputStream = 4,
};

#define kDeviceUID       "MacRemoteMic_UID"
#define kDeviceModelUID  "MacRemoteMic_ModelUID"
#define kDeviceName      "Mac Remote (iPhone)"
#define kManufacturer    "Mac Remote"
#define kSampleRate      48000.0
#define kChannels        2
#define kBytesPerFrame   (kChannels * sizeof(Float32))
/// Frames between two timestamps: also the size of the ring.
#define kRingFrames      16384

// MARK: - State

static AudioServerPlugInHostRef gHost = NULL;
static _Atomic UInt32 gRefCount = 0;
static pthread_mutex_t gStateMutex = PTHREAD_MUTEX_INITIALIZER;
static UInt32 gIORunning = 0;
static UInt64 gAnchorHostTime = 0;
static UInt64 gTimeStampCount = 0;
static Float64 gHostTicksPerFrame = 0;
/// Interleaved audio (L R L R…), indexed by sample time modulo kRingFrames.
static Float32 gRing[kRingFrames * kChannels];

// MARK: - Interface (declarations)

static HRESULT Mic_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG Mic_AddRef(void* inDriver);
static ULONG Mic_Release(void* inDriver);
static OSStatus Mic_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus Mic_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID);
static OSStatus Mic_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus Mic_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus Mic_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus Mic_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static OSStatus Mic_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo);
static Boolean Mic_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress);
static OSStatus Mic_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable);
static OSStatus Mic_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32* outDataSize);
static OSStatus Mic_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData);
static OSStatus Mic_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, const void* inData);
static OSStatus Mic_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus Mic_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus Mic_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed);
static OSStatus Mic_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace);
static OSStatus Mic_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);
static OSStatus Mic_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer);
static OSStatus Mic_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo);

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    Mic_QueryInterface, Mic_AddRef, Mic_Release,
    Mic_Initialize, Mic_CreateDevice, Mic_DestroyDevice,
    Mic_AddDeviceClient, Mic_RemoveDeviceClient,
    Mic_PerformDeviceConfigurationChange, Mic_AbortDeviceConfigurationChange,
    Mic_HasProperty, Mic_IsPropertySettable, Mic_GetPropertyDataSize, Mic_GetPropertyData, Mic_SetPropertyData,
    Mic_StartIO, Mic_StopIO, Mic_GetZeroTimeStamp,
    Mic_WillDoIOOperation, Mic_BeginIOOperation, Mic_DoIOOperation, Mic_EndIOOperation,
};
static AudioServerPlugInDriverInterface* gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

// MARK: - Factory (CFPlugIn looks it up by the name given in Info.plist)

void* MacRemoteMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);
void* MacRemoteMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (!CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) return NULL;
    return gDriverRef;
}

static HRESULT Mic_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) return kAudioHardwareIllegalOperationError;
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        atomic_fetch_add(&gRefCount, 1);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG Mic_AddRef(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    return atomic_fetch_add(&gRefCount, 1) + 1;
}

static ULONG Mic_Release(void* inDriver) {
    if (inDriver != gDriverRef) return 0;
    UInt32 current = atomic_load(&gRefCount);
    while (current > 0 && !atomic_compare_exchange_weak(&gRefCount, &current, current - 1)) {}
    return current > 0 ? current - 1 : 0;
}

// MARK: - Basic operations

static OSStatus Mic_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = inHost;
    struct mach_timebase_info timebase;
    mach_timebase_info(&timebase);
    // Host clock ticks per frame.
    gHostTicksPerFrame = (1000000000.0 / kSampleRate) * ((Float64)timebase.denom / (Float64)timebase.numer);
    memset(gRing, 0, sizeof(gRing));
    return kAudioHardwareNoError;
}

static OSStatus Mic_CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus Mic_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus Mic_AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    return inDeviceObjectID == kObjectDevice ? kAudioHardwareNoError : kAudioHardwareBadObjectError;
}

static OSStatus Mic_RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo* inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef) return kAudioHardwareBadObjectError;
    return inDeviceObjectID == kObjectDevice ? kAudioHardwareNoError : kAudioHardwareBadObjectError;
}

static OSStatus Mic_PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

static OSStatus Mic_AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void* inChangeInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

// MARK: - Properties

static AudioStreamBasicDescription StreamFormat(void) {
    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    format.mSampleRate = kSampleRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    format.mBytesPerPacket = kBytesPerFrame;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = kBytesPerFrame;
    format.mChannelsPerFrame = kChannels;
    format.mBitsPerChannel = 32;
    return format;
}

static Boolean IsStream(AudioObjectID object) {
    return object == kObjectInputStream || object == kObjectOutputStream;
}

/// Device streams for a scope (global: both).
static UInt32 DeviceStreams(AudioObjectPropertyScope scope, AudioObjectID* out) {
    UInt32 count = 0;
    if (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeInput) out[count++] = kObjectInputStream;
    if (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeOutput) out[count++] = kObjectOutputStream;
    return count;
}

static Boolean Mic_HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL) return false;
    UInt32 size = 0;
    return Mic_GetPropertyDataSize(inDriver, inObjectID, 0, inAddress, 0, NULL, &size) == kAudioHardwareNoError;
}

static OSStatus Mic_IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable) {
    if (inDriver != gDriverRef || inAddress == NULL || outIsSettable == NULL) return kAudioHardwareIllegalOperationError;
    if (!Mic_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) return kAudioHardwareUnknownPropertyError;
    // Fixed format and rate: 48 kHz stereo floating point.
    *outIsSettable = false;
    return kAudioHardwareNoError;
}

static OSStatus Mic_GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32* outDataSize) {
    (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef || inAddress == NULL || outDataSize == NULL) return kAudioHardwareIllegalOperationError;
    AudioObjectID scratch[2];
    switch (inObjectID) {
    case kObjectPlugIn:
        switch (inAddress->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass: *outDataSize = sizeof(AudioClassID); return 0;
        case kAudioObjectPropertyOwner: *outDataSize = sizeof(AudioObjectID); return 0;
        case kAudioObjectPropertyManufacturer:
        case kAudioPlugInPropertyResourceBundle: *outDataSize = sizeof(CFStringRef); return 0;
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList: *outDataSize = sizeof(AudioObjectID); return 0;
        case kAudioPlugInPropertyTranslateUIDToDevice: *outDataSize = sizeof(AudioObjectID); return 0;
        case kAudioPlugInPropertyBoxList: *outDataSize = 0; return 0;
        }
        return kAudioHardwareUnknownPropertyError;

    case kObjectDevice:
        switch (inAddress->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass: *outDataSize = sizeof(AudioClassID); return 0;
        case kAudioObjectPropertyOwner: *outDataSize = sizeof(AudioObjectID); return 0;
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyManufacturer:
        case kAudioDevicePropertyDeviceUID:
        case kAudioDevicePropertyModelUID: *outDataSize = sizeof(CFStringRef); return 0;
        case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyStreams:
            *outDataSize = DeviceStreams(inAddress->mScope, scratch) * sizeof(AudioObjectID); return 0;
        case kAudioObjectPropertyControlList: *outDataSize = 0; return 0;
        case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning:
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyIsHidden:
        case kAudioDevicePropertyZeroTimeStampPeriod: *outDataSize = sizeof(UInt32); return 0;
        case kAudioDevicePropertyRelatedDevices: *outDataSize = sizeof(AudioObjectID); return 0;
        case kAudioDevicePropertyNominalSampleRate: *outDataSize = sizeof(Float64); return 0;
        case kAudioDevicePropertyAvailableNominalSampleRates: *outDataSize = sizeof(AudioValueRange); return 0;
        case kAudioDevicePropertyPreferredChannelsForStereo: *outDataSize = 2 * sizeof(UInt32); return 0;
        }
        return kAudioHardwareUnknownPropertyError;

    case kObjectInputStream:
    case kObjectOutputStream:
        switch (inAddress->mSelector) {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass: *outDataSize = sizeof(AudioClassID); return 0;
        case kAudioObjectPropertyOwner: *outDataSize = sizeof(AudioObjectID); return 0;
        case kAudioObjectPropertyName: *outDataSize = sizeof(CFStringRef); return 0;
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioStreamPropertyIsActive:
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel:
        case kAudioStreamPropertyLatency: *outDataSize = sizeof(UInt32); return 0;
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: *outDataSize = sizeof(AudioStreamBasicDescription); return 0;
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: *outDataSize = sizeof(AudioStreamRangedDescription); return 0;
        }
        return kAudioHardwareUnknownPropertyError;
    }
    return kAudioHardwareBadObjectError;
}

#define NEED(type) do { if (inDataSize < sizeof(type)) return kAudioHardwareBadPropertySizeError; *outDataSize = sizeof(type); } while (0)

static OSStatus Mic_GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || inAddress == NULL || outDataSize == NULL || (outData == NULL && inDataSize > 0)) {
        return kAudioHardwareIllegalOperationError;
    }
    const AudioObjectPropertySelector selector = inAddress->mSelector;

    switch (inObjectID) {
    case kObjectPlugIn:
        switch (selector) {
        case kAudioObjectPropertyBaseClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
        case kAudioObjectPropertyClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioPlugInClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(AudioObjectID); *(AudioObjectID*)outData = kAudioObjectUnknown; return 0;
        case kAudioObjectPropertyManufacturer: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(kManufacturer); return 0;
        case kAudioPlugInPropertyResourceBundle: NEED(CFStringRef); *(CFStringRef*)outData = CFSTR(""); return 0;
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList:
            *outDataSize = inDataSize >= sizeof(AudioObjectID) ? sizeof(AudioObjectID) : 0;
            if (*outDataSize) *(AudioObjectID*)outData = kObjectDevice;
            return 0;
        case kAudioPlugInPropertyBoxList: *outDataSize = 0; return 0;
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            NEED(AudioObjectID);
            if (inQualifierDataSize != sizeof(CFStringRef) || inQualifierData == NULL) return kAudioHardwareBadPropertySizeError;
            CFStringRef uid = *(const CFStringRef*)inQualifierData;
            *(AudioObjectID*)outData = (uid != NULL && CFEqual(uid, CFSTR(kDeviceUID))) ? kObjectDevice : kAudioObjectUnknown;
            return 0;
        }
        }
        return kAudioHardwareUnknownPropertyError;

    case kObjectDevice:
        switch (selector) {
        case kAudioObjectPropertyBaseClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
        case kAudioObjectPropertyClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioDeviceClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(AudioObjectID); *(AudioObjectID*)outData = kObjectPlugIn; return 0;
        // The host releases the strings we return: CFSTR constants can't be over-released,
        // so they're handed out retained.
        case kAudioObjectPropertyName: NEED(CFStringRef); *(CFStringRef*)outData = CFRetain(CFSTR(kDeviceName)); return 0;
        case kAudioObjectPropertyManufacturer: NEED(CFStringRef); *(CFStringRef*)outData = CFRetain(CFSTR(kManufacturer)); return 0;
        case kAudioDevicePropertyDeviceUID: NEED(CFStringRef); *(CFStringRef*)outData = CFRetain(CFSTR(kDeviceUID)); return 0;
        case kAudioDevicePropertyModelUID: NEED(CFStringRef); *(CFStringRef*)outData = CFRetain(CFSTR(kDeviceModelUID)); return 0;
        case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyStreams: {
            AudioObjectID streams[2];
            UInt32 count = DeviceStreams(inAddress->mScope, streams);
            UInt32 fits = inDataSize / sizeof(AudioObjectID);
            if (fits < count) count = fits;
            memcpy(outData, streams, count * sizeof(AudioObjectID));
            *outDataSize = count * sizeof(AudioObjectID);
            return 0;
        }
        case kAudioObjectPropertyControlList: *outDataSize = 0; return 0;
        case kAudioDevicePropertyTransportType: NEED(UInt32); *(UInt32*)outData = kAudioDeviceTransportTypeVirtual; return 0;
        case kAudioDevicePropertyRelatedDevices: NEED(AudioObjectID); *(AudioObjectID*)outData = kObjectDevice; return 0;
        case kAudioDevicePropertyClockDomain: NEED(UInt32); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyDeviceIsAlive: NEED(UInt32); *(UInt32*)outData = 1; return 0;
        case kAudioDevicePropertyDeviceIsRunning: {
            NEED(UInt32);
            pthread_mutex_lock(&gStateMutex);
            *(UInt32*)outData = gIORunning > 0 ? 1 : 0;
            pthread_mutex_unlock(&gStateMutex);
            return 0;
        }
        // Can be chosen as a microphone, but never as an output (nor as the system output).
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            NEED(UInt32); *(UInt32*)outData = inAddress->mScope == kAudioObjectPropertyScopeInput ? 1 : 0; return 0;
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: NEED(UInt32); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyLatency: NEED(UInt32); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertySafetyOffset: NEED(UInt32); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyIsHidden: NEED(UInt32); *(UInt32*)outData = 0; return 0;
        case kAudioDevicePropertyZeroTimeStampPeriod: NEED(UInt32); *(UInt32*)outData = kRingFrames; return 0;
        case kAudioDevicePropertyNominalSampleRate: NEED(Float64); *(Float64*)outData = kSampleRate; return 0;
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            NEED(AudioValueRange);
            AudioValueRange range = { kSampleRate, kSampleRate };
            *(AudioValueRange*)outData = range;
            return 0;
        }
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
            ((UInt32*)outData)[0] = 1;
            ((UInt32*)outData)[1] = 2;
            *outDataSize = 2 * sizeof(UInt32);
            return 0;
        }
        }
        return kAudioHardwareUnknownPropertyError;

    case kObjectInputStream:
    case kObjectOutputStream: {
        const Boolean input = inObjectID == kObjectInputStream;
        switch (selector) {
        case kAudioObjectPropertyBaseClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioObjectClassID; return 0;
        case kAudioObjectPropertyClass: NEED(AudioClassID); *(AudioClassID*)outData = kAudioStreamClassID; return 0;
        case kAudioObjectPropertyOwner: NEED(AudioObjectID); *(AudioObjectID*)outData = kObjectDevice; return 0;
        case kAudioObjectPropertyName:
            NEED(CFStringRef); *(CFStringRef*)outData = CFRetain(input ? CFSTR("Micrófono del iPhone") : CFSTR("Hacia el micrófono")); return 0;
        case kAudioObjectPropertyOwnedObjects: *outDataSize = 0; return 0;
        case kAudioStreamPropertyIsActive: NEED(UInt32); *(UInt32*)outData = 1; return 0;
        case kAudioStreamPropertyDirection: NEED(UInt32); *(UInt32*)outData = input ? 1 : 0; return 0;
        case kAudioStreamPropertyTerminalType:
            NEED(UInt32); *(UInt32*)outData = input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker; return 0;
        case kAudioStreamPropertyStartingChannel: NEED(UInt32); *(UInt32*)outData = 1; return 0;
        case kAudioStreamPropertyLatency: NEED(UInt32); *(UInt32*)outData = 0; return 0;
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
            NEED(AudioStreamBasicDescription); *(AudioStreamBasicDescription*)outData = StreamFormat(); return 0;
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: {
            NEED(AudioStreamRangedDescription);
            AudioStreamRangedDescription ranged;
            ranged.mFormat = StreamFormat();
            ranged.mSampleRateRange.mMinimum = kSampleRate;
            ranged.mSampleRateRange.mMaximum = kSampleRate;
            *(AudioStreamRangedDescription*)outData = ranged;
            return 0;
        }
        }
        return kAudioHardwareUnknownPropertyError;
    }
    }
    return kAudioHardwareBadObjectError;
}

static OSStatus Mic_SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize, const void* inData) {
    (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef || inAddress == NULL) return kAudioHardwareIllegalOperationError;
    // Asking for the format or rate it already has is valid; anything else isn't.
    if (inObjectID == kObjectDevice && inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (inDataSize != sizeof(Float64) || inData == NULL) return kAudioHardwareBadPropertySizeError;
        return *(const Float64*)inData == kSampleRate ? kAudioHardwareNoError : kAudioDeviceUnsupportedFormatError;
    }
    if (IsStream(inObjectID) && (inAddress->mSelector == kAudioStreamPropertyVirtualFormat || inAddress->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        if (inDataSize != sizeof(AudioStreamBasicDescription) || inData == NULL) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription* format = inData;
        AudioStreamBasicDescription ours = StreamFormat();
        return (format->mSampleRate == ours.mSampleRate && format->mFormatID == ours.mFormatID
                && format->mChannelsPerFrame == ours.mChannelsPerFrame && format->mBitsPerChannel == ours.mBitsPerChannel)
            ? kAudioHardwareNoError : kAudioDeviceUnsupportedFormatError;
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: - Input and output

static OSStatus Mic_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectDevice) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateMutex);
    if (gIORunning == 0) {
        gAnchorHostTime = mach_absolute_time();
        gTimeStampCount = 0;
        memset(gRing, 0, sizeof(gRing));
    }
    gIORunning++;
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

static OSStatus Mic_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectDevice) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gStateMutex);
    if (gIORunning > 0) gIORunning--;
    pthread_mutex_unlock(&gStateMutex);
    return kAudioHardwareNoError;
}

/// The device clock: one timestamp every kRingFrames frames, paced by the host clock.
static OSStatus Mic_GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectDevice || !outSampleTime || !outHostTime || !outSeed) {
        return kAudioHardwareBadObjectError;
    }
    const Float64 ticksPerPeriod = gHostTicksPerFrame * kRingFrames;
    const UInt64 now = mach_absolute_time();
    const Float64 elapsed = (Float64)(now - gAnchorHostTime);
    if (elapsed >= (Float64)(gTimeStampCount + 1) * ticksPerPeriod) gTimeStampCount++;
    *outSampleTime = (Float64)(gTimeStampCount * kRingFrames);
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)gTimeStampCount * ticksPerPeriod);
    *outSeed = 1;
    return kAudioHardwareNoError;
}

static OSStatus Mic_WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo, Boolean* outWillDoInPlace) {
    (void)inClientID;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectDevice || !outWillDo || !outWillDoInPlace) return kAudioHardwareBadObjectError;
    *outWillDo = inOperationID == kAudioServerPlugInIOOperationReadInput || inOperationID == kAudioServerPlugInIOOperationWriteMix;
    *outWillDoInPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus Mic_BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return (inDriver == gDriverRef && inDeviceObjectID == kObjectDevice) ? kAudioHardwareNoError : kAudioHardwareBadObjectError;
}

static OSStatus Mic_EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return (inDriver == gDriverRef && inDeviceObjectID == kObjectDevice) ? kAudioHardwareNoError : kAudioHardwareBadObjectError;
}

/// Ring position for a sample time (negative too).
static UInt32 RingIndex(Float64 sampleTime) {
    SInt64 frame = (SInt64)sampleTime % kRingFrames;
    if (frame < 0) frame += kRingFrames;
    return (UInt32)frame;
}

static OSStatus Mic_DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo, void* ioMainBuffer, void* ioSecondaryBuffer) {
    (void)inClientID; (void)ioSecondaryBuffer;
    if (inDriver != gDriverRef || inDeviceObjectID != kObjectDevice || !IsStream(inStreamObjectID) || inIOCycleInfo == NULL) {
        return kAudioHardwareBadObjectError;
    }
    if (ioMainBuffer == NULL || inIOBufferFrameSize == 0 || inIOBufferFrameSize > kRingFrames) return kAudioHardwareNoError;
    Float32* buffer = ioMainBuffer;

    if (inOperationID == kAudioServerPlugInIOOperationWriteMix && inStreamObjectID == kObjectOutputStream) {
        UInt32 start = RingIndex(inIOCycleInfo->mOutputTime.mSampleTime);
        UInt32 first = inIOBufferFrameSize;
        if (start + first > kRingFrames) first = kRingFrames - start;
        memcpy(&gRing[start * kChannels], buffer, first * kBytesPerFrame);
        memcpy(gRing, buffer + first * kChannels, (inIOBufferFrameSize - first) * kBytesPerFrame);
    } else if (inOperationID == kAudioServerPlugInIOOperationReadInput && inStreamObjectID == kObjectInputStream) {
        UInt32 start = RingIndex(inIOCycleInfo->mInputTime.mSampleTime);
        UInt32 first = inIOBufferFrameSize;
        if (start + first > kRingFrames) first = kRingFrames - start;
        memcpy(buffer, &gRing[start * kChannels], first * kBytesPerFrame);
        memcpy(buffer + first * kChannels, gRing, (inIOBufferFrameSize - first) * kBytesPerFrame);
        // Whatever is read gets cleared: if the iPhone stops talking, you hear silence and not a full loop of the ring.
        memset(&gRing[start * kChannels], 0, first * kBytesPerFrame);
        memset(gRing, 0, (inIOBufferFrameSize - first) * kBytesPerFrame);
    }
    return kAudioHardwareNoError;
}
