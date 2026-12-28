// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "NotchLume",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NotchLume", targets: ["NotchLume"]),
        // Biblioteca carregada pelo /usr/bin/perl para falar com o MediaRemote (ver NotchLumeMediaBridge.m).
        .library(name: "NotchLumeMediaBridge", type: .dynamic, targets: ["NotchLumeMediaBridge"]),
    ],
    targets: [
        .target(
            name: "NotchLumeMediaBridge",
            path: "Sources/NotchLumeMediaBridge",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [.linkedFramework("Foundation")]
        ),
        // Fones Bluetooth (deteção BLE, emparelhar/ligar, protocolo Nothing). Sem UI, para se poder testar.
        .target(
            name: "NotchLumeBuds",
            path: "Sources/NotchLumeBuds",
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("IOBluetooth"),
            ]
        ),
        .testTarget(
            name: "NotchLumeBudsTests",
            dependencies: ["NotchLumeBuds"],
            path: "Tests/NotchLumeBudsTests"
        ),
        // Partilha de ficheiros Mac ↔ telemóvel na rede local (mesmo protocolo do Android).
        .target(name: "NotchLumeShare", path: "Sources/NotchLumeShare"),
        .testTarget(name: "NotchLumeShareTests", dependencies: ["NotchLumeShare"], path: "Tests/NotchLumeShareTests"),
        // Links de seguimento no site de cada transportadora.
        .target(name: "NotchLumeParcels", path: "Sources/NotchLumeParcels"),
        .testTarget(name: "NotchLumeParcelsTests", dependencies: ["NotchLumeParcels"], path: "Tests/NotchLumeParcelsTests"),
        // Monitor de sistema avançado (CPU, memória, swap, discos, rede, processos) e a janela do módulo.
        .target(
            name: "NotchLumeMonitor",
            path: "Sources/NotchLumeMonitor",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI"), .linkedFramework("Charts")]
        ),
        .testTarget(name: "NotchLumeMonitorTests", dependencies: ["NotchLumeMonitor"], path: "Tests/NotchLumeMonitorTests"),
        // Reconhecimento facial (antiga FaceNotch): motor (câmara, Vision, liveness) e módulo.
        .target(name: "FaceLoginCore", path: "Sources/FaceLoginCore"),
        .testTarget(name: "FaceLoginCoreTests", dependencies: ["FaceLoginCore"], path: "Tests/FaceLoginCoreTests"),
        .target(name: "NotchLumeFace", dependencies: ["FaceLoginCore"], path: "Sources/NotchLumeFace"),
        .testTarget(name: "NotchLumeFaceTests", dependencies: ["NotchLumeFace"], path: "Tests/NotchLumeFaceTests"),
        .executableTarget(
            name: "NotchLume",
            dependencies: ["NotchLumeBuds", "NotchLumeShare", "NotchLumeFace", "NotchLumeMonitor", "NotchLumeParcels"],
            path: "Sources/NotchLume",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("Intents"),
            ]
        ),
    ]
)
