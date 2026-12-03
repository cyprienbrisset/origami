import Foundation
import OrigamiCore
@preconcurrency import Virtualization

/// Configuration de l'atelier : la VM Linux qui héberge les conteneurs d'Origami.
public struct WorkshopConfiguration: Sendable, Codable, Equatable {
    /// Dossier de l'hôte partagé dans la VM (virtiofs).
    public struct Share: Sendable, Codable, Equatable {
        public var tag: String
        public var path: String
        public var readOnly: Bool

        public init(tag: String, path: String, readOnly: Bool = false) {
            self.tag = tag
            self.path = path
            self.readOnly = readOnly
        }
    }

    public var cpus: Int
    public var memoryMiB: UInt64
    public var kernelPath: String
    /// Image de démarrage de l'ancien système invité (Alpine). Ignorée dès que l'image système
    /// (`systemImagePath`) est là ; gardée pour lire les configurations existantes.
    public var initialRamdiskPath: String?
    public var commandLine: String
    /// Disque de données (image brute) : images, conteneurs et volumes.
    public var dataDiskPath: String
    public var dataDiskGiB: UInt64
    /// Disque des volumes copie-à-l'écriture (image brute creuse, formatée en btrfs par l'invité) :
    /// chaque volume d'Origami y est un sous-volume, et brancher une base en fait un instantané.
    public var volumesDiskPath: String
    public var volumesDiskGiB: UInt64 = 64
    public var shares: [Share]
    /// Adresse MAC fixe, pour que la VM garde la même adresse IP d'un démarrage à l'autre.
    public var macAddress: String
    public var consoleLogPath: String
    /// Mémoire dense : placement mémoire et aléa des runtimes déterministes dans les conteneurs,
    /// pour que la mémoire commune d'une image de base ne soit occupée qu'une fois (PRD §21.5).
    /// Retire l'ASLR et l'aléa de hachage des conteneurs : adapté au développement local.
    public var denseMemory: Bool = true
    /// Swap compressé en mémoire (zram) de l'invité, en % de la mémoire de la VM (0 : aucun).
    /// Reçoit la mémoire des branches endormies et les pages froides (PRD §23.3).
    public var zramPercent: Int = 50
    /// Plafond du cache de fichiers de l'invité (Mio, 0 : aucun). Virtualization.framework ne rend
    /// jamais au Mac la mémoire déjà touchée par la VM : sans plafond, le cache de Linux la fait
    /// monter jusqu'à la taille de la VM. Au-delà, l'agent invité libère le cache en trop. macOS garde
    /// déjà les disques de la VM dans son propre cache : une relecture reste rapide.
    public var pageCacheMiB: Int = 512
    /// Pliage profond : hibernation des branches, poids CPU, mémoire juste suffisante, KSM guidé, ballon.
    public var deepFolding = DeepFolding()
    /// Synchronisation des écritures des disques de la VM sur le Mac.
    public var diskSynchronization: DiskSynchronization = .fsync
    /// Kubernetes (k3s) dans la VM, sur le runtime Docker ; API sur localhost:26443 et contexte
    /// kubectl « origami ». Désactivé par défaut (≈ 500 Mio de mémoire).
    public var kubernetes = false

    /// Ce que coûte un `fsync` de l'invité (bases de données, journaux) :
    /// - `full` : `F_FULLFSYNC` sur le Mac, les données survivent à une coupure de courant (≈ 50 fsync/s mesurés) ;
    /// - `fsync` : `fsync` du Mac, survivent à un plantage de la VM ou de l'app, pas forcément à une coupure ;
    /// - `none` : aucune synchronisation, le plus rapide, pour des données jetables.
    public enum DiskSynchronization: String, Sendable, Codable, CaseIterable {
        case full, fsync, none

        var mode: VZDiskImageSynchronizationMode {
            switch self {
            case .full: .full
            case .fsync: .fsync
            case .none: .none
            }
        }
    }

    /// Port vsock sur lequel l'invité expose l'API Docker.
    public static let dockerPort: UInt32 = 2375
    /// Port vsock de contrôle : une connexion demande l'arrêt propre de l'invité.
    public static let controlPort: UInt32 = 2377
    /// Port vsock du relais des ports publiés : l'hôte écrit « <port>\n », puis le flux TCP.
    public static let forwardPort: UInt32 = 2378
    /// Port vsock des compteurs mémoire de l'invité (une ligne JSON par connexion).
    public static let statsPort: UInt32 = 2379
    /// Port vsock de l'agent invité `origami-guestd` (une ligne par requête, une ligne JSON par réponse).
    public static let guestPort: UInt32 = 2380

    public init(
        cpus: Int,
        memoryMiB: UInt64,
        kernelPath: String,
        initialRamdiskPath: String?,
        commandLine: String,
        dataDiskPath: String,
        dataDiskGiB: UInt64,
        shares: [Share],
        macAddress: String,
        consoleLogPath: String
    ) {
        self.cpus = cpus
        self.memoryMiB = memoryMiB
        self.kernelPath = kernelPath
        self.initialRamdiskPath = initialRamdiskPath
        self.commandLine = commandLine
        self.dataDiskPath = dataDiskPath
        self.dataDiskGiB = dataDiskGiB
        self.volumesDiskPath = Self.volumesDiskPath(besides: dataDiskPath)
        self.shares = shares
        self.macAddress = macAddress
        self.consoleLogPath = consoleLogPath
    }

    /// Configuration par défaut sous `~/.origami` : moitié des cœurs (2 à 8), 4 Gio de mémoire, disque de 64 Gio.
    /// `root` : dossier du moteur (`~/.origami`, ou celui d'un moteur d'essai) ; noyau, disques et
    /// console y sont rangés, pour qu'un second moteur ne touche jamais aux disques du premier.
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser, root: URL? = nil) -> WorkshopConfiguration {
        let root = root ?? home.appendingPathComponent(".origami")
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return WorkshopConfiguration(
            cpus: min(max(cores / 2, 2), 8),
            memoryMiB: 4096,
            kernelPath: root.appendingPathComponent("guest/vmlinuz").path,
            initialRamdiskPath: nil,
            // origami.home : chemin du dossier personnel, monté au même endroit dans la VM.
            commandLine: "console=hvc0 quiet origami.home=\(home.path)",
            dataDiskPath: root.appendingPathComponent("data/disk.img").path,
            dataDiskGiB: 64,
            shares: [Share(tag: "home", path: home.path)],
            macAddress: VZMACAddress.randomLocallyAdministered().string,
            consoleLogPath: root.appendingPathComponent("logs/console.log").path
        )
    }

    /// Image du système invité (squashfs, `scripts/build-guest.sh`), à côté du noyau : attachée en
    /// lecture seule comme troisième disque (/dev/vdc) et montée comme racine par le noyau.
    public var systemImagePath: String {
        URL(fileURLWithPath: kernelPath).deletingLastPathComponent().appendingPathComponent("rootfs.img").path
    }

    /// Vrai si l'image système est installée : démarrage sans image de démarrage (initramfs).
    public var usesSystemImage: Bool { FileManager.default.fileExists(atPath: systemImagePath) }

    /// Emplacement par défaut du disque des volumes : à côté du disque de données.
    static func volumesDiskPath(besides dataDiskPath: String) -> String {
        URL(fileURLWithPath: dataDiskPath).deletingLastPathComponent().appendingPathComponent("volumes.img").path
    }

    /// Ligne de commande effectivement transmise au noyau de l'invité.
    public var effectiveCommandLine: String {
        // Racine : l'image système, en lecture seule ; origami-init la recouvre d'une surcouche en mémoire.
        let root = usesSystemImage ? " root=/dev/vdc rootfstype=squashfs ro init=/sbin/origami-init" : ""
        // psi=1 : le pliage profond (M2, juste assez de mémoire) lit memory.pressure de chaque conteneur.
        let line = "\(commandLine)\(root) psi=1 origami.zram=\(zramPercent) origami.cache=\(pageCacheMiB)"
        let dense = denseMemory ? "\(line) origami.dense=1" : line
        return kubernetes ? "\(dense) origami.k8s=1" : dense
    }

    private enum CodingKeys: String, CodingKey {
        case cpus, memoryMiB, kernelPath, initialRamdiskPath, commandLine, dataDiskPath, dataDiskGiB
        case volumesDiskPath, volumesDiskGiB
        case shares, macAddress, consoleLogPath, denseMemory, zramPercent, pageCacheMiB, deepFolding, diskSynchronization
        case kubernetes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cpus = try container.decode(Int.self, forKey: .cpus)
        memoryMiB = try container.decode(UInt64.self, forKey: .memoryMiB)
        kernelPath = try container.decode(String.self, forKey: .kernelPath)
        initialRamdiskPath = try container.decodeIfPresent(String.self, forKey: .initialRamdiskPath)
        commandLine = try container.decode(String.self, forKey: .commandLine)
        dataDiskPath = try container.decode(String.self, forKey: .dataDiskPath)
        dataDiskGiB = try container.decode(UInt64.self, forKey: .dataDiskGiB)
        // Configurations antérieures au disque des volumes : il est créé au besoin à côté du disque de données.
        volumesDiskPath = try container.decodeIfPresent(String.self, forKey: .volumesDiskPath)
            ?? Self.volumesDiskPath(besides: dataDiskPath)
        volumesDiskGiB = try container.decodeIfPresent(UInt64.self, forKey: .volumesDiskGiB) ?? 64
        shares = try container.decode([Share].self, forKey: .shares)
        macAddress = try container.decode(String.self, forKey: .macAddress)
        consoleLogPath = try container.decode(String.self, forKey: .consoleLogPath)
        // Les configurations antérieures à cette option passent en mémoire dense.
        denseMemory = try container.decodeIfPresent(Bool.self, forKey: .denseMemory) ?? true
        zramPercent = try container.decodeIfPresent(Int.self, forKey: .zramPercent) ?? 50
        pageCacheMiB = try container.decodeIfPresent(Int.self, forKey: .pageCacheMiB) ?? 512
        deepFolding = try container.decodeIfPresent(DeepFolding.self, forKey: .deepFolding) ?? DeepFolding()
        diskSynchronization = try container.decodeIfPresent(DiskSynchronization.self, forKey: .diskSynchronization) ?? .fsync
        kubernetes = try container.decodeIfPresent(Bool.self, forKey: .kubernetes) ?? false
    }

    // MARK: Validation

    public func validate() throws {
        let minCPU = VZVirtualMachineConfiguration.minimumAllowedCPUCount
        let maxCPU = VZVirtualMachineConfiguration.maximumAllowedCPUCount
        guard (minCPU...maxCPU).contains(cpus) else {
            throw OrigamiError.invalidManifest("nombre de processeurs \(cpus) hors limites (\(minCPU) à \(maxCPU))")
        }
        let memory = memoryMiB * 1024 * 1024
        let minMemory = VZVirtualMachineConfiguration.minimumAllowedMemorySize
        let maxMemory = VZVirtualMachineConfiguration.maximumAllowedMemorySize
        guard memory >= max(minMemory, 512 * 1024 * 1024), memory <= maxMemory else {
            throw OrigamiError.invalidManifest("mémoire \(memoryMiB) Mio hors limites (512 Mio à \(maxMemory / 1_048_576) Mio)")
        }
        guard memoryMiB % 4 == 0 else { throw OrigamiError.invalidManifest("la mémoire doit être un multiple de 4 Mio") }
        guard (4...2048).contains(dataDiskGiB) else {
            throw OrigamiError.invalidManifest("disque de données \(dataDiskGiB) Gio hors limites (4 à 2048)")
        }
        guard (4...2048).contains(volumesDiskGiB) else {
            throw OrigamiError.invalidManifest("disque des volumes \(volumesDiskGiB) Gio hors limites (4 à 2048)")
        }
        guard URL(fileURLWithPath: volumesDiskPath).standardizedFileURL != URL(fileURLWithPath: dataDiskPath).standardizedFileURL else {
            throw OrigamiError.invalidManifest("le disque des volumes doit être distinct du disque de données")
        }
        guard (0...200).contains(zramPercent) else {
            throw OrigamiError.invalidManifest("zramPercent \(zramPercent) hors limites (0 à 200 % de la mémoire)")
        }
        guard (0...65_536).contains(pageCacheMiB) else {
            throw OrigamiError.invalidManifest("pageCacheMiB \(pageCacheMiB) hors limites (0 à 65536 Mio, 0 : aucun plafond)")
        }
        if let problem = deepFolding.problems.first {
            throw OrigamiError.invalidManifest("deepFolding.\(problem)")
        }
        guard VZMACAddress(string: macAddress) != nil else { throw OrigamiError.invalidManifest("adresse MAC invalide \(macAddress)") }
        var tags = Set<String>()
        for share in shares {
            guard tags.insert(share.tag).inserted else { throw OrigamiError.invalidManifest("partage « \(share.tag) » en double") }
            guard share.tag.range(of: "^[a-z0-9][a-z0-9-]{0,35}$", options: .regularExpression) != nil else {
                throw OrigamiError.invalidManifest("étiquette de partage invalide « \(share.tag) »")
            }
            // Le dossier personnel est partagé par défaut (comme les autres moteurs du Mac) ; la racine, jamais.
            guard URL(fileURLWithPath: share.path).standardizedFileURL.path != "/" else {
                throw OrigamiError.invalidManifest("la racine du disque ne peut pas être partagée avec la VM")
            }
        }
        let boot = usesSystemImage ? [systemImagePath] : [initialRamdiskPath ?? systemImagePath]
        for path in [kernelPath] + boot + shares.map(\.path) {
            guard FileManager.default.fileExists(atPath: path) else { throw OrigamiError.notFound(path) }
        }
    }

    // MARK: Fichiers

    /// Crée le disque de données et celui des volumes (fichiers creux : n'occupent que l'espace réellement écrit).
    /// Les données des conteneurs ne sont accessibles qu'à l'utilisateur (dossiers 700, fichiers 600).
    public func prepareDataDisk() throws {
        let url = URL(fileURLWithPath: dataDiskPath)
        let directories = [url, URL(fileURLWithPath: volumesDiskPath), URL(fileURLWithPath: consoleLogPath)].map { $0.deletingLastPathComponent() }
        for directory in Set(directories) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            chmod(directory.path, 0o700)
            chmod(directory.deletingLastPathComponent().path, 0o700)
        }
        try Self.prepareSparseDisk(at: dataDiskPath, gib: dataDiskGiB)
        try Self.prepareSparseDisk(at: volumesDiskPath, gib: volumesDiskGiB)
    }

    /// Crée (ou agrandit, jamais ne réduit) une image disque creuse, lisible par l'utilisateur seul.
    static func prepareSparseDisk(at path: String, gib: UInt64) throws {
        let size = gib * 1024 * 1024 * 1024
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        chmod(path, 0o600)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        if ((attributes[.size] as? NSNumber)?.uint64Value ?? 0) < size {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            try handle.truncate(atOffset: size)
            try handle.close()
        }
    }

    // MARK: Virtualization.framework

    func makeVirtualMachineConfiguration(console: FileHandle) throws -> VZVirtualMachineConfiguration {
        let configuration = VZVirtualMachineConfiguration()
        configuration.cpuCount = cpus
        configuration.memorySize = memoryMiB * 1024 * 1024

        let bootLoader = VZLinuxBootLoader(kernelURL: URL(fileURLWithPath: kernelPath))
        bootLoader.initialRamdiskURL = usesSystemImage ? nil : initialRamdiskPath.map(URL.init(fileURLWithPath:))
        bootLoader.commandLine = effectiveCommandLine
        configuration.bootLoader = bootLoader

        let disk = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: dataDiskPath), readOnly: false,
                                                          cachingMode: .automatic, synchronizationMode: diskSynchronization.mode)
        // Ordre fixe : /dev/vda (données, ext4), /dev/vdb (volumes, btrfs).
        let volumes = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: volumesDiskPath), readOnly: false,
                                                             cachingMode: .automatic, synchronizationMode: diskSynchronization.mode)
        configuration.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: disk), VZVirtioBlockDeviceConfiguration(attachment: volumes)]
        // /dev/vdc : le système (squashfs), en lecture seule ; jamais modifié par l'invité.
        if usesSystemImage {
            let system = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: systemImagePath), readOnly: true,
                                                                cachingMode: .cached, synchronizationMode: .none)
            configuration.storageDevices.append(VZVirtioBlockDeviceConfiguration(attachment: system))
        }

        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        network.macAddress = VZMACAddress(string: macAddress)!
        configuration.networkDevices = [network]

        let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
        serial.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil, fileHandleForWriting: console)
        configuration.serialPorts = [serial]

        configuration.directorySharingDevices = shares.map { share in
            let device = VZVirtioFileSystemDeviceConfiguration(tag: share.tag)
            device.share = VZSingleDirectoryShare(directory: VZSharedDirectory(url: URL(fileURLWithPath: share.path), readOnly: share.readOnly))
            return device
        }

        configuration.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        configuration.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        try configuration.validate()
        return configuration
    }
}
