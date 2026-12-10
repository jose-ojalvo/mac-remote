// Banco de pruebas del micrófono virtual: carga el .driver como lo haría coreaudiod y lo usa
// sin instalarlo. Uso: driver_test <ruta a MacRemoteMic.driver>
#include <CoreAudio/AudioServerPlugIn.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static int failures = 0;
#define CHECK(cond, ...) do { if (!(cond)) { failures++; printf("✘ "); printf(__VA_ARGS__); printf("\n"); } else { printf("✔ "); printf(__VA_ARGS__); printf("\n"); } } while (0)

static OSStatus HostPropertiesChanged(AudioServerPlugInHostRef h, AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress* a) { (void)h; (void)o; (void)n; (void)a; return 0; }
static OSStatus HostCopy(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef* d) { (void)h; (void)k; *d = NULL; return 0; }
static OSStatus HostWrite(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef d) { (void)h; (void)k; (void)d; return 0; }
static OSStatus HostDelete(AudioServerPlugInHostRef h, CFStringRef k) { (void)h; (void)k; return 0; }
static OSStatus HostRequest(AudioServerPlugInHostRef h, AudioObjectID o, UInt64 a, void* i) { (void)h; (void)o; (void)a; (void)i; return 0; }

static AudioServerPlugInHostInterface host = { HostPropertiesChanged, HostCopy, HostWrite, HostDelete, HostRequest };

static AudioServerPlugInDriverRef driver;
#define D (*driver)

static UInt32 getU32(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress address = { selector, scope, kAudioObjectPropertyElementMain };
    UInt32 value = 0xFFFFFFFF, size = 0;
    OSStatus status = D->GetPropertyData(driver, object, 0, &address, 0, NULL, sizeof(value), &size, &value);
    return status == 0 && size == sizeof(value) ? value : 0xFFFFFFFF;
}

static CFStringRef getString(AudioObjectID object, AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress address = { selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    CFStringRef value = NULL; UInt32 size = 0;
    D->GetPropertyData(driver, object, 0, &address, 0, NULL, sizeof(value), &size, &value);
    return value;
}

static AudioServerPlugInIOCycleInfo cycle(Float64 inputTime, Float64 outputTime, UInt32 frames) {
    AudioServerPlugInIOCycleInfo info;
    memset(&info, 0, sizeof(info));
    info.mNominalIOBufferFrameSize = frames;
    info.mInputTime.mSampleTime = inputTime;
    info.mOutputTime.mSampleTime = outputTime;
    return info;
}

/// Escribe una rampa en la salida en `time` y comprueba que la entrada la devuelve igual en `time`.
static void loopback(Float64 time, UInt32 frames, const char* label) {
    static Float32 written[4096 * 2], read[4096 * 2];
    for (UInt32 i = 0; i < frames * 2; i++) written[i] = (Float32)((i % 997) / 997.0 - 0.5);
    AudioServerPlugInIOCycleInfo info = cycle(time, time, frames);
    D->DoIOOperation(driver, 2, 4, 1, kAudioServerPlugInIOOperationWriteMix, frames, &info, written, NULL);
    memset(read, 0x7F, sizeof(read));
    D->DoIOOperation(driver, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, frames, &info, read, NULL);
    CHECK(memcmp(written, read, frames * 2 * sizeof(Float32)) == 0, "%s: lo que entra por la salida sale igual por el micrófono", label);
    // Se vuelve a leer: ya no queda nada (silencio, no repeticiones).
    D->DoIOOperation(driver, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, frames, &info, read, NULL);
    Float32 peak = 0;
    for (UInt32 i = 0; i < frames * 2; i++) peak = fmaxf(peak, fabsf(read[i]));
    CHECK(peak == 0, "%s: lo ya leído se borra", label);
}

int main(int argc, const char* argv[]) {
    if (argc < 2) { printf("uso: driver_test MacRemoteMic.driver\n"); return 2; }
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8*)argv[1], (CFIndex)strlen(argv[1]), true);
    CFBundleRef bundle = CFBundleCreate(NULL, url);
    if (!bundle || !CFBundleLoadExecutable(bundle)) { printf("✘ no se pudo cargar %s\n", argv[1]); return 1; }

    // Lo mismo que hace coreaudiod: buscar la fábrica que dice el Info.plist.
    CFDictionaryRef factories = CFBundleGetValueForInfoDictionaryKey(bundle, CFSTR("CFPlugInFactories"));
    CHECK(factories && CFDictionaryGetCount(factories) == 1, "Info.plist declara una fábrica");
    const void* keys[1]; const void* values[1];
    CFDictionaryGetKeysAndValues(factories, keys, values);
    void* (*factory)(CFAllocatorRef, CFUUIDRef) = CFBundleGetFunctionPointerForName(bundle, (CFStringRef)values[0]);
    CHECK(factory != NULL, "la fábrica existe en el binario");
    CHECK(factory(NULL, CFUUIDGetConstantUUIDWithBytes(NULL, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16)) == NULL, "otro tipo de plug-in: no responde");
    driver = factory(NULL, kAudioServerPlugInTypeUUID);
    CHECK(driver != NULL, "crea el controlador");

    void* iface = NULL;
    CFUUIDBytes ifaceBytes = CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID);
    CHECK(D->QueryInterface(driver, ifaceBytes, &iface) == 0 && iface == driver, "da la interfaz de controlador");
    D->Release(driver);
    CHECK(D->Initialize(driver, &host) == 0, "se inicializa");

    // Lista de dispositivos y traducción del UID.
    AudioObjectPropertyAddress address = { kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    AudioObjectID device = 0; UInt32 size = 0;
    D->GetPropertyData(driver, kAudioObjectPlugInObject, 0, &address, 0, NULL, sizeof(device), &size, &device);
    CHECK(size == sizeof(device) && device == 2, "un dispositivo");
    address.mSelector = kAudioPlugInPropertyTranslateUIDToDevice;
    CFStringRef uid = CFSTR("MacRemoteMic_UID");
    AudioObjectID found = 0;
    D->GetPropertyData(driver, kAudioObjectPlugInObject, 0, &address, sizeof(uid), &uid, sizeof(found), &size, &found);
    CHECK(found == 2, "el UID lleva al dispositivo");

    CFStringRef name = getString(2, kAudioObjectPropertyName);
    CHECK(name && CFEqual(name, CFSTR("Mac Remote (iPhone)")), "se llama «Mac Remote (iPhone)»");
    if (name) CFRelease(name);
    CHECK(getU32(2, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) == 1, "se puede elegir como micrófono");
    CHECK(getU32(2, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 0, "no se puede elegir como altavoz");
    CHECK(getU32(2, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeGlobal) == 0, "ni para los sonidos del sistema");
    CHECK(getU32(3, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 1, "el stream 3 es de entrada");
    CHECK(getU32(4, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 0, "el stream 4 es de salida");

    address = (AudioObjectPropertyAddress){ kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain };
    AudioObjectID streams[4] = {0}; size = 0;
    D->GetPropertyData(driver, 2, 0, &address, 0, NULL, sizeof(streams), &size, streams);
    CHECK(size == sizeof(AudioObjectID) && streams[0] == 3, "en el ámbito de entrada solo está el micrófono");

    address = (AudioObjectPropertyAddress){ kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    AudioStreamBasicDescription format; size = 0;
    D->GetPropertyData(driver, 3, 0, &address, 0, NULL, sizeof(format), &size, &format);
    CHECK(format.mSampleRate == 48000 && format.mChannelsPerFrame == 2 && format.mBitsPerChannel == 32, "48 kHz, estéreo, 32 bits");

    // Datos absurdos: errores, no fallos.
    UInt32 tiny = 0;
    address.mSelector = kAudioStreamPropertyVirtualFormat;
    CHECK(D->GetPropertyData(driver, 3, 0, &address, 0, NULL, 1, &size, &tiny) == kAudioHardwareBadPropertySizeError, "un búfer pequeño se rechaza");
    CHECK(D->GetPropertyData(driver, 99, 0, &address, 0, NULL, sizeof(format), &size, &format) != 0, "un objeto que no existe se rechaza");
    address.mSelector = 'zzzz';
    CHECK(!D->HasProperty(driver, 2, 0, &address), "una propiedad desconocida no existe");
    Float64 rate = 44100;
    address = (AudioObjectPropertyAddress){ kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    CHECK(D->SetPropertyData(driver, 2, 0, &address, 0, NULL, sizeof(rate), &rate) != 0, "no acepta otra frecuencia");

    // Entrada y salida.
    CHECK(D->StartIO(driver, 2, 1) == 0, "arranca");
    CHECK(getU32(2, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 1, "dice que está en marcha");
    Boolean will = false, inPlace = false;
    D->WillDoIOOperation(driver, 2, 1, kAudioServerPlugInIOOperationReadInput, &will, &inPlace);
    CHECK(will, "lee la entrada");
    D->WillDoIOOperation(driver, 2, 1, kAudioServerPlugInIOOperationWriteMix, &will, &inPlace);
    CHECK(will, "escribe la salida");
    D->WillDoIOOperation(driver, 2, 1, kAudioServerPlugInIOOperationProcessOutput, &will, &inPlace);
    CHECK(!will, "no procesa nada más");

    loopback(1000, 512, "en medio del anillo");
    loopback(16384 - 100, 512, "dando la vuelta al anillo");
    loopback(-300, 256, "con tiempo negativo");
    AudioServerPlugInIOCycleInfo big = cycle(0, 0, 100000);
    CHECK(D->DoIOOperation(driver, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, 100000, &big, NULL, NULL) == 0, "un búfer enorme o nulo no lo tumba");

    Float64 sampleTime = -1; UInt64 hostTime = 0, seed = 0;
    CHECK(D->GetZeroTimeStamp(driver, 2, 1, &sampleTime, &hostTime, &seed) == 0 && sampleTime == 0 && seed == 1, "marca de tiempo inicial");

    CHECK(D->StopIO(driver, 2, 1) == 0, "se para");
    CHECK(getU32(2, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 0, "dice que está parado");

    printf(failures ? "\n%d fallos\n" : "\nMicrófono virtual: todo bien\n", failures);
    return failures ? 1 : 0;
}
