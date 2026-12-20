// swift-tools-version: 6.4
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .treatAllWarnings(as: .error),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility")
]

let kernelSettings: [SwiftSetting] = strictSettings + [.strictMemorySafety()]

let aemiDependency: Package.Dependency =
    Context.environment["AEMIHTML_LOCAL_DEPS"] != nil
    ? .package(path: "../Aemi")
    : .package(url: "https://github.com/g-cqd/Aemi.git", from: "0.1.13")

let isDev = Context.environment["AEMIHTML_DEV"] != nil

var package = Package(
    name: "AemiHTML",
    platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18), .watchOS(.v11), .visionOS(.v2)],
    products: [
        .library(name: "AemiHTML", targets: ["AemiHTML"]),
        .library(name: "AemiHTMLEntities", targets: ["AemiHTMLEntities"]),
        .library(name: "AemiXML", targets: ["AemiXML"])
    ],
    dependencies: [aemiDependency],
    targets: [
        .target(name: "AemiHTMLEntities", swiftSettings: kernelSettings),
        .target(
            name: "AemiHTML",
            dependencies: [
                "AemiHTMLEntities",
                .product(name: "AemiKernel", package: "Aemi"),
                .product(name: "AemiKernels", package: "Aemi")
            ],
            swiftSettings: kernelSettings
        ),
        .target(
            name: "AemiXML",
            dependencies: [.product(name: "AemiKernel", package: "Aemi")],
            swiftSettings: kernelSettings
        ),
        .testTarget(name: "AemiXMLTests", dependencies: ["AemiXML"], swiftSettings: strictSettings),
        .testTarget(
            name: "AemiHTMLTests",
            dependencies: [
                "AemiHTML",
                "AemiHTMLEntities",
                .product(name: "AemiTestKit", package: "Aemi")
            ],
            swiftSettings: strictSettings
        )
    ]
)

if isDev {
    package.dependencies.append(.package(url: "https://github.com/ordo-one/benchmark", from: "1.38.0"))
    package.targets.append(
        .executableTarget(
            name: "AemiHTMLSuite",
            dependencies: ["AemiHTML", .product(name: "Benchmark", package: "benchmark")],
            path: "Benchmarks/AemiHTMLSuite",
            swiftSettings: strictSettings,
            plugins: [.plugin(name: "BenchmarkPlugin", package: "benchmark")]
        )
    )
}
