// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Imemodoki", platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/azooKey/AzooKeyKanaKanjiConverter.git", .upToNextMinor(from: "0.8.0"))],
    targets: [.executableTarget(name: "Imemodoki", dependencies: [
        .product(name: "KanaKanjiConverterModuleWithDefaultDictionary", package: "AzooKeyKanaKanjiConverter")
    ])], swiftLanguageModes: [.v5])
