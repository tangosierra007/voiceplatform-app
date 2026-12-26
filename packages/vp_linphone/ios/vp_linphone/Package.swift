// swift-tools-version: 5.9
// VoicePlatform's liblinphone plugin for iOS.
//
// VpCore is plain Swift (Foundation only), so its tests run without a phone:
//
//   Linux: swift test
//   Mac:   VP_CORE_ONLY=1 swift test
//
// Everything that needs iOS (Flutter, liblinphone, CallKit, PushKit) is in the
// vp_linphone target, which only exists on a Mac. VP_CORE_ONLY leaves it out
// there too: `swift test` builds for macOS, and FlutterFramework is a package
// the Flutter tool makes beside this one only inside an app build.
//
// The names are the Flutter tool's rule for a plugin (swift_package_manager.dart
// in flutter_tools): the package and target are the plugin's name, the library
// is that name with hyphens, and Flutter comes from ../FlutterFramework.
//
// liblinphone comes from Belledonne's own release, pinned by version and
// checksum. AMR, Codec2, H.264 and the test frameworks are left out: neither
// linphone nor mediastreamer2 links them.
//
// bctoolbox-ios looks removable, as nothing links it, but it must stay: bctoolbox
// opens it by path while the app runs, and throws if it isn't there. By its source,
// the app would start, then crash as it first registers. tool/ios/sdk_frameworks.sh
// stops a build without it.

import PackageDescription

let linphoneVersion = "5.5.49"
let linphoneBase =
  "https://download.linphone.org/releases/ios/spm/novideo/linphone-sdk-swift-ios-\(linphoneVersion)/XCFrameworks"
let linphoneFrameworks: [(name: String, checksum: String)] = [
  ("bctoolbox-ios", "8f059f2ef0600f198caed9ecfe058fd6c1b21d50e8f59a702901682e85a53290"),
  ("bctoolbox", "86e2ce82fb0faa5efae630f63ddf0fc71f767094f195871bf2dafce441660953"),
  ("belcard", "fb590e1e5a7787daa35bf6c40d54db427a648fd60e1f86e7795e512776a9c514"),
  ("belle-sip", "f2846678e7ef4905b71823879ad20dcc22138e4c6d03dded085ada713090a43f"),
  ("belr", "56dc000adf506cc61f34c5bedfb822682969344b6c6eb51a2ebe06f97ae160c4"),
  ("lime", "54ef9e09140f91d90c73104b666224ef2affd4bf25f223ee5cdebbc90413b05d"),
  ("linphone", "b5c578aaab4ad2feafdeb6e779096be84a0864dfb28dfc36a6a403a46aec9000"),
  ("mbedcrypto", "f9972edf0df18b86d7858b48137704312aae494fca31a40e9885b82d6d7ac1b4"),
  ("mbedtls", "87b443add29909fd7647ded960fb166169ff736be3e12560cd4209a339a58ad1"),
  ("mbedx509", "08b8b6882d7bacb7da38be46d6f62eac4555876e7c7b13d44ae92dab662571c2"),
  ("mediastreamer2", "59ee57e87924126a7cede3680887795033932453162ee5f816b40d2a98a79a22"),
  ("ortp", "3deda1fc0f44392db3de512de3177be9452bab437468f88ae7519501864a48fa"),
]

var products: [Product] = []
var dependencies: [Package.Dependency] = []
var targets: [Target] = [
  .target(name: "VpCore"),
  .testTarget(name: "VpCoreTests", dependencies: ["VpCore"]),
]

#if os(macOS)
let coreOnly = Context.environment["VP_CORE_ONLY"] != nil
#else
let coreOnly = true
#endif

if !coreOnly {
  products.append(.library(name: "vp-linphone", targets: ["vp_linphone"]))
  dependencies.append(.package(name: "FlutterFramework", path: "../FlutterFramework"))
  targets += linphoneFrameworks.map {
    .binaryTarget(name: $0.name, url: "\(linphoneBase)/\($0.name).xcframework.zip", checksum: $0.checksum)
  }
  targets += [
    .target(name: "linphonesw", dependencies: linphoneFrameworks.map { .target(name: $0.name) }),
    .target(
      name: "vp_linphone",
      dependencies: [
        "VpCore", "linphonesw",
        .product(name: "FlutterFramework", package: "FlutterFramework"),
      ]
    ),
  ]
}

let package = Package(
  name: "vp_linphone",
  platforms: [.iOS("17.0"), .macOS("14.0")],
  products: products,
  dependencies: dependencies,
  targets: targets
)
