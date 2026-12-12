#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOUSBHost/IOUSBHost.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <unistd.h>

static const uint16_t kProdikeysVID = 0x041e;
static const uint16_t kProdikeysPID = 0x2801;
static const uint16_t kAppPort = 41901;    // Helper -> ProdikeysMIDI.app
static const uint16_t kCmdPort = 41902;    // ProdikeysMIDI.app -> Helper

static volatile sig_atomic_t gRunning = 1;
static BOOL gDebug = NO;
static int gUdpSock = -1;
static struct sockaddr_in gAppAddr;

static IOUSBHostDevice *gDevice = nil;
static IOUSBHostInterface *gInterface1 = nil;
static IOUSBHostInterface *gInterface0 = nil;
static IOUSBHostPipe *gPipe1In = nil;
static IOUSBHostPipe *gPipe0In = nil;
static IOUSBHostPipe *gPipe1Out = nil; // Interrupt OUT de la Interface 1: por aquí envía macOS los reportes de salida
static dispatch_queue_t gUsbQueue = nil;
static uint8_t gCaptureMode = 0; // 1 = interface-only, 2 = full-device

static void logMsg(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    fprintf(stderr, "[prodikeys-usb-helper] %s\n", msg.UTF8String);
    fflush(stderr);
}

static void sendUDP(uint8_t tag, const uint8_t *payload, size_t len) {
    if (gUdpSock < 0 || len > 512) return;
    uint8_t buf[520];
    buf[0] = tag;
    if (len > 0 && payload != NULL) {
        memcpy(buf + 1, payload, len);
    }
    sendto(gUdpSock, buf, len + 1, 0, (struct sockaddr *)&gAppAddr, sizeof(gAppAddr));
}

static void sendStatus(BOOL connected) {
    if (connected) {
        uint8_t payload[1] = { gCaptureMode };
        sendUDP(0xFE, payload, 1);
    } else {
        sendUDP(0xFF, NULL, 0);
    }
}

static BOOL sendSetReport6(uint8_t state);

static BOOL sendOutputReport6(uint8_t state) {
    if (!gInterface1) return NO;
    if (gPipe1Out) {
        // Así envía macOS los reportes de salida HID. Los endpoints interrupt no admiten
        // tiempo límite en IOUSBHost (debe ser 0), por eso el envío es asíncrono.
        NSError *outErr = nil;
        NSMutableData *buf = [gInterface1 ioDataWithCapacity:3 error:&outErr];
        if (buf && buf.length >= 3) {
            uint8_t *b = (uint8_t *)buf.mutableBytes;
            memset(b, 0, buf.length);
            b[0] = 0x06; b[1] = 0x01; b[2] = state;
            BOOL queued = [gPipe1Out enqueueIORequestWithData:buf
                                            completionTimeout:0
                                                        error:&outErr
                                            completionHandler:^(IOReturn status, NSUInteger sent) {
                (void)buf;
                if (status == kIOReturnSuccess) {
                    logMsg(@"Reporte 6 enviado por el endpoint de salida: [0x06, 0x01, 0x%02x] (%lu bytes)", state, (unsigned long)sent);
                } else {
                    logMsg(@"Endpoint de salida falló (status=0x%x); se usa SET_REPORT", (unsigned int)status);
                    // Fuera de la cola USB: aquí no conviene una llamada síncrona.
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ sendSetReport6(state); });
                }
            }];
            if (queued) return YES;
        }
        logMsg(@"Error en el endpoint de salida: %@ (code=0x%lx); se usa SET_REPORT", outErr.localizedDescription, (long)outErr.code);
    }
    return sendSetReport6(state);
}

static BOOL sendSetReport6(uint8_t state) {
    if (!gInterface1) return NO;
    IOUSBDeviceRequest req;
    req.bmRequestType = 0x21; // Host-to-device | Class | Interface
    req.bRequest = 0x09;      // HID SET_REPORT
    req.wValue = 0x0206;      // Output report (0x02), Report ID 6
    req.wIndex = 1;           // Interface 1
    req.wLength = 3;

    uint8_t raw[3] = { 0x06, 0x01, state };
    NSMutableData *data = [NSMutableData dataWithBytes:raw length:3];
    NSUInteger transferred = 0;
    NSError *err = nil;
    BOOL ok = [gInterface1 sendDeviceRequest:req
                                        data:data
                            bytesTransferred:&transferred
                           completionTimeout:1.0
                                       error:&err];
    if (ok) {
        logMsg(@"SET_REPORT 6 enviado: [0x06, 0x01, 0x%02x] (%lu bytes)", state, (unsigned long)transferred);
    } else {
        logMsg(@"Error en SET_REPORT 6 (0x%02x): %@", state, err.localizedDescription);
    }
    return ok;
}

static void sendKeyboardLEDs(uint8_t ledMask) {
    if (!gInterface0) return;
    IOUSBDeviceRequest req;
    req.bmRequestType = 0x21;
    req.bRequest = 0x09;
    req.wValue = 0x0200; // Output report, Report ID 0
    req.wIndex = 0;      // Interface 0
    req.wLength = 1;
    NSMutableData *data = [NSMutableData dataWithBytes:&ledMask length:1];
    NSUInteger transferred = 0;
    [gInterface0 sendDeviceRequest:req data:data bytesTransferred:&transferred completionTimeout:0.5 error:nil];
}

static uint8_t findInterruptInEndpoint(IOUSBHostInterface *iface, uint16_t *outMaxPacket) {
    const IOUSBConfigurationDescriptor *cfg = iface.configurationDescriptor;
    const IOUSBInterfaceDescriptor *desc = iface.interfaceDescriptor;
    if (!cfg || !desc) return 0;

    const IOUSBEndpointDescriptor *ep = NULL;
    while ((ep = IOUSBGetNextEndpointDescriptor(cfg, desc, (const IOUSBDescriptorHeader *)ep)) != NULL) {
        uint8_t dir = IOUSBGetEndpointDirection(ep);
        uint8_t type = IOUSBGetEndpointType(ep);
        uint8_t addr = IOUSBGetEndpointAddress(ep);
        uint16_t maxPkt = IOUSBGetEndpointMaxPacketSize(kIOUSBHostConnectionSpeedFull, ep);
        logMsg(@"  Interface %u Endpoint 0x%02x: dir=%u type=%u maxPacket=%u interval=%u",
               desc->bInterfaceNumber, addr, dir, type, maxPkt, ep->bInterval);
        if (dir == kIOUSBEndpointDirectionIn && type == kIOUSBEndpointTypeInterrupt) {
            if (outMaxPacket) *outMaxPacket = maxPkt;
            return addr;
        }
    }
    return 0;
}

// Diagnóstico: registra los primeros paquetes del piano (Interface 1). De la Interface 0
// solo se anota que llegó algo, nunca el contenido, porque son pulsaciones del usuario.
static void logFirstPackets(uint8_t ifaceTag, const uint8_t *bytes, NSUInteger len) {
    static int seen1 = 0;
    static BOOL seen0 = NO;
    if (ifaceTag == 0) {
        if (!seen0) {
            seen0 = YES;
            logMsg(@"IF0: primer paquete QWERTY recibido.");
        }
        return;
    }
    if (seen1 >= 20) return;
    seen1++;
    NSMutableString *hex = [NSMutableString string];
    for (NSUInteger i = 0; i < len; i++) [hex appendFormat:@"%02x ", bytes[i]];
    logMsg(@"IF1 paquete %d (%luB): %@", seen1, (unsigned long)len, hex);
}

static uint8_t findInterruptOutEndpoint(IOUSBHostInterface *iface) {
    const IOUSBConfigurationDescriptor *cfg = iface.configurationDescriptor;
    const IOUSBInterfaceDescriptor *desc = iface.interfaceDescriptor;
    if (!cfg || !desc) return 0;
    const IOUSBEndpointDescriptor *ep = NULL;
    while ((ep = IOUSBGetNextEndpointDescriptor(cfg, desc, (const IOUSBDescriptorHeader *)ep)) != NULL) {
        if (IOUSBGetEndpointDirection(ep) == kIOUSBEndpointDirectionOut &&
            IOUSBGetEndpointType(ep) == kIOUSBEndpointTypeInterrupt) {
            uint8_t addr = IOUSBGetEndpointAddress(ep);
            logMsg(@"  Interface %u Endpoint 0x%02x: salida interrupt", desc->bInterfaceNumber, addr);
            return addr;
        }
    }
    return 0;
}

static void scheduleInterruptRead(IOUSBHostPipe *pipe, NSMutableData *buf, uint8_t ifaceTag) {
    if (!gRunning || !pipe || !buf) return;
    NSError *err = nil;
    BOOL ok = [pipe enqueueIORequestWithData:buf
                           completionTimeout:0
                                       error:&err
                           completionHandler:^(IOReturn status, NSUInteger bytesTransferred) {
        if (!gRunning) return;
        if (status == kIOReturnSuccess && bytesTransferred > 0) {
            const uint8_t *bytes = (const uint8_t *)buf.bytes;
            if (gDebug) {
                NSMutableString *hex = [NSMutableString string];
                for (NSUInteger i = 0; i < bytesTransferred; i++) {
                    [hex appendFormat:@"%02x ", bytes[i]];
                }
                logMsg(@"IF%u IN (%luB): %@", ifaceTag, (unsigned long)bytesTransferred, hex);
            }
            logFirstPackets(ifaceTag, bytes, bytesTransferred);
            sendUDP(ifaceTag, bytes, bytesTransferred);
            scheduleInterruptRead(pipe, buf, ifaceTag);
        } else if (status == kIOReturnAborted || status == kIOReturnNotResponding || status == kIOReturnNoDevice) {
            logMsg(@"IF%u pipe detenido (status=0x%x)", ifaceTag, (unsigned int)status);
            if (ifaceTag == 1) {
                gRunning = 0;
            }
        } else {
            logMsg(@"IF%u error de lectura (status=0x%x), limpiando stall...", ifaceTag, (unsigned int)status);
            [pipe clearStallWithError:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)), gUsbQueue, ^{
                scheduleInterruptRead(pipe, buf, ifaceTag);
            });
        }
    }];
    if (!ok) {
        logMsg(@"IF%u error en enqueueIORequest: %@", ifaceTag, err.localizedDescription);
    }
}

static io_service_t findMatchingService(CFMutableDictionaryRef dict) {
    if (!dict) return IO_OBJECT_NULL;
    return IOServiceGetMatchingService(kIOMainPortDefault, dict);
}

static BOOL getIntProperty(io_registry_entry_t entry, CFStringRef key, int *outVal) {
    CFTypeRef prop = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!prop) return NO;
    BOOL ok = NO;
    if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
        ok = CFNumberGetValue((CFNumberRef)prop, kCFNumberIntType, outVal);
    }
    CFRelease(prop);
    return ok;
}

static void cleanupUSB(void) {
    sendStatus(NO);
    if (gPipe1In) {
        [gPipe1In abortWithOption:IOUSBHostAbortOptionSynchronous error:nil];
        gPipe1In = nil;
    }
    if (gPipe1Out) {
        [gPipe1Out abortWithOption:IOUSBHostAbortOptionSynchronous error:nil];
        gPipe1Out = nil;
    }
    if (gPipe0In) {
        [gPipe0In abortWithOption:IOUSBHostAbortOptionSynchronous error:nil];
        gPipe0In = nil;
    }
    if (gInterface1) {
        [gInterface1 destroy];
        gInterface1 = nil;
    }
    if (gInterface0) {
        [gInterface0 destroy];
        gInterface0 = nil;
    }
    if (gDevice) {
        logMsg(@"Liberando dispositivo USB (restaurando drivers nativos de macOS)...");
        [gDevice destroy];
        gDevice = nil;
    }
}

static void handleSignal(int sig) {
    (void)sig;
    gRunning = 0;
}

static BOOL hasStringProperty(io_registry_entry_t entry, CFStringRef key) {
    CFTypeRef prop = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!prop) return NO;
    BOOL has = (CFGetTypeID(prop) == CFStringGetTypeID());
    CFRelease(prop);
    return has;
}

static BOOL setupUSB(void) {
    gUsbQueue = dispatch_queue_create("me.marcelopcx.prodikeys.usb", DISPATCH_QUEUE_SERIAL);
    NSError *err = nil;

    // Capturar IOUSBHostDevice completo (documentado oficialmente por Apple con privilegios root)
    CFMutableDictionaryRef devMatch = [IOUSBHostDevice createMatchingDictionaryWithVendorID:@(kProdikeysVID)
                                                                                  productID:@(kProdikeysPID)
                                                                                  bcdDevice:nil
                                                                                deviceClass:nil
                                                                             deviceSubclass:nil
                                                                             deviceProtocol:nil
                                                                                      speed:nil
                                                                             productIDArray:nil];
    io_service_t devSvc = findMatchingService(devMatch);
    if (devSvc == IO_OBJECT_NULL) {
        logMsg(@"No se encontró Creative Prodikeys PC-MIDI (041E:2801). ¿Está conectado por USB?");
        return NO;
    }

    err = nil;
    gDevice = [[IOUSBHostDevice alloc] initWithIOService:devSvc
                                                 options:IOUSBHostObjectInitOptionsDeviceCapture
                                                   queue:gUsbQueue
                                                   error:&err
                                         interestHandler:nil];
    if (!gDevice) {
        logMsg(@"Error capturando IOUSBHostDevice: %@ (code=%ld)", err.localizedDescription, (long)err.code);
        IOObjectRelease(devSvc);
        return NO;
    }
    logMsg(@"IOUSBHostDevice capturado correctamente.");

    err = nil;
    if (![gDevice configureWithValue:1 matchInterfaces:NO error:&err]) {
        logMsg(@"Error en configureWithValue:1 matchInterfaces:NO: %@ (code=%ld)", err.localizedDescription, (long)err.code);
        IOObjectRelease(devSvc);
        return NO;
    }
    logMsg(@"Configuración USB 1 activada (matchInterfaces=NO). Esperando interfaces hijas...");

    // Dar tiempo al kernel para terminar los drivers HID anteriores y publicar las interfaces limpias.
    usleep(150000);

    for (int attempt = 1; attempt <= 25 && (!gInterface1 || !gInterface0); attempt++) {
        io_iterator_t childIter = IO_OBJECT_NULL;
        if (IORegistryEntryGetChildIterator(devSvc, kIOServicePlane, &childIter) == KERN_SUCCESS) {
            io_service_t child;
            while ((child = IOIteratorNext(childIter)) != IO_OBJECT_NULL) {
                if (IOObjectConformsTo(child, "IOUSBHostInterface")) {
                    int ifNum = -1;
                    BOOL stillOwned = hasStringProperty(child, CFSTR("UsbExclusiveOwner"));
                    if (!stillOwned && getIntProperty(child, CFSTR("bInterfaceNumber"), &ifNum)) {
                        if (ifNum == 1 && !gInterface1) {
                            err = nil;
                            gInterface1 = [[IOUSBHostInterface alloc] initWithIOService:child
                                                                                options:IOUSBHostObjectInitOptionsNone
                                                                                  queue:gUsbQueue
                                                                                  error:&err
                                                                        interestHandler:nil];
                            if (gInterface1) {
                                logMsg(@"Interface 1 (MIDI) abierta en intento %d.", attempt);
                            } else {
                                logMsg(@"Reintento %d abriendo Interface 1: %@ (code=%ld)",
                                       attempt, err.localizedDescription, (long)err.code);
                            }
                        } else if (ifNum == 0 && !gInterface0) {
                            err = nil;
                            gInterface0 = [[IOUSBHostInterface alloc] initWithIOService:child
                                                                                options:IOUSBHostObjectInitOptionsNone
                                                                                  queue:gUsbQueue
                                                                                  error:&err
                                                                        interestHandler:nil];
                            if (gInterface0) {
                                logMsg(@"Interface 0 (QWERTY) abierta en intento %d.", attempt);
                            }
                        }
                    }
                }
                IOObjectRelease(child);
            }
            IOObjectRelease(childIter);
        }
        if (!gInterface1 || !gInterface0) {
            usleep(100000);
        }
    }
    IOObjectRelease(devSvc);

    if (!gInterface1) {
        logMsg(@"No se pudo abrir Interface 1 tras 25 intentos.");
        return NO;
    }
    gCaptureMode = 2;

    // Configurar pipe Interrupt IN en Interface 1 (MIDI)
    uint16_t maxPkt1 = 64;
    uint8_t ep1 = findInterruptInEndpoint(gInterface1, &maxPkt1);
    if (ep1 == 0) {
        logMsg(@"No se encontró endpoint Interrupt IN en Interface 1.");
        return NO;
    }

    err = nil;
    gPipe1In = [gInterface1 copyPipeWithAddress:ep1 error:&err];
    if (!gPipe1In) {
        logMsg(@"Error creando pipe 0x%02x en Interface 1: %@", ep1, err.localizedDescription);
        return NO;
    }

    uint8_t ep1Out = findInterruptOutEndpoint(gInterface1);
    if (ep1Out != 0) {
        gPipe1Out = [gInterface1 copyPipeWithAddress:ep1Out error:&err];
        if (!gPipe1Out) logMsg(@"No se pudo abrir el endpoint de salida 0x%02x: %@", ep1Out, err.localizedDescription);
    } else {
        logMsg(@"La Interface 1 no tiene endpoint de salida; se usará SET_REPORT.");
    }

    // Inicializar modo operacional MIDI (0xC1). Va por el endpoint de salida: enviada solo como
    // SET_REPORT, el teclado manda los botones pero no las teclas del piano.
    sendOutputReport6(0xc1);

    // Encolar dos lecturas paralelas en Interface 1 para latencia mínima
    NSUInteger bufSize1 = MAX((NSUInteger)64, (NSUInteger)maxPkt1);
    for (int i = 0; i < 2; i++) {
        NSMutableData *buf1 = [gInterface1 ioDataWithCapacity:bufSize1 error:&err];
        if (!buf1) {
            logMsg(@"Error asignando ioData en Interface 1: %@", err.localizedDescription);
            return NO;
        }
        scheduleInterruptRead(gPipe1In, buf1, 1);
    }

    // Configurar pipe Interrupt IN en Interface 0 (QWERTY) con tamaño EXACTO de wMaxPacketSize (8B)
    // para que cada reporte de teclado se entregue al instante sin esperar un segundo paquete.
    if (gInterface0) {
        uint16_t maxPkt0 = 8;
        uint8_t ep0 = findInterruptInEndpoint(gInterface0, &maxPkt0);
        if (ep0 != 0) {
            gPipe0In = [gInterface0 copyPipeWithAddress:ep0 error:nil];
            if (gPipe0In) {
                NSUInteger bufSize0 = (maxPkt0 > 0) ? (NSUInteger)maxPkt0 : 8;
                NSMutableData *buf0 = [gInterface0 ioDataWithCapacity:bufSize0 error:nil];
                if (buf0) {
                    scheduleInterruptRead(gPipe0In, buf0, 0);
                }
            }
        }
    }

    sendStatus(YES);
    logMsg(@"Captura USB MIDI lista (modo %u). Enviando paquetes a 127.0.0.1:%u", gCaptureMode, kAppPort);
    return YES;
}

static void startCommandListener(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int sock = socket(AF_INET, SOCK_DGRAM, 0);
        if (sock < 0) return;

        int yes = 1;
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(kCmdPort);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

        if (bind(sock, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
            logMsg(@"Aviso: no se pudo escuchar comandos en UDP %u", kCmdPort);
            close(sock);
            return;
        }

        struct timeval tv = { .tv_sec = 0, .tv_usec = 250000 };
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

        uint8_t cmd[16];
        while (gRunning) {
            ssize_t n = recvfrom(sock, cmd, sizeof(cmd), 0, NULL, NULL);
            if (n <= 0) continue;
            if (cmd[0] == 0x01 && n >= 2) {
                uint8_t state = cmd[1];
                dispatch_async(gUsbQueue, ^{ sendOutputReport6(state); });
            } else if (cmd[0] == 0x02 && n >= 2) {
                uint8_t leds = cmd[1];
                dispatch_async(gUsbQueue, ^{ sendKeyboardLEDs(leds); });
            } else if (cmd[0] == 0xFF) {
                logMsg(@"Recibida orden de cierre desde ProdikeysMIDI.app");
                gRunning = 0;
            }
        }
        close(sock);
    });
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--debug") == 0 || strcmp(argv[i], "-v") == 0) {
                gDebug = YES;
            }
        }

        signal(SIGINT, handleSignal);
        signal(SIGTERM, handleSignal);

        gUdpSock = socket(AF_INET, SOCK_DGRAM, 0);
        memset(&gAppAddr, 0, sizeof(gAppAddr));
        gAppAddr.sin_family = AF_INET;
        gAppAddr.sin_port = htons(kAppPort);
        gAppAddr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

        if (!setupUSB()) {
            cleanupUSB();
            return 1;
        }

        startCommandListener();

        int tick = 0;
        while (gRunning) {
            usleep(100000);
            tick++;
            if (tick % 20 == 0) {
                sendStatus(YES);
            }
        }

        cleanupUSB();
        if (gUdpSock >= 0) close(gUdpSock);
        logMsg(@"prodikeys-usb-helper finalizado.");
        return 0;
    }
}
