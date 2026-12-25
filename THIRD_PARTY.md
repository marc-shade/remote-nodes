# Third-party code and notices

Remote Nodes includes a modified copy of [rootshellVNC](Vendor/rootshell-vnc) by Rootshell LLC and Kit Knox under its [MIT license](Vendor/rootshell-vnc/LICENSE). The fork includes local changes for macOS rendering, input, recovery and streaming. Its [Metal source](Vendor/rootshell-vnc/Metal/VNCBrightness.ci.metal) and [build script](Vendor/rootshell-vnc/Metal/build.sh) accompany the compiled kernel. The package retains the upstream copyright and license text.

## Swift packages

Both application projects use the same [resolved dependency graph](RemoteNodesDirect.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved). Each source link points to the pinned revision. Version numbers and license names are for navigation. The linked notices contain the applicable terms and exceptions.

| Package | Version | License | Bundled documents |
| --- | --- | --- | --- |
| [BigInt](https://github.com/attaswift/BigInt/tree/e07e00fa1fd435143a2dcf8b7eec9a7710b2fdfe) | 5.7.0 | MIT | [License](Resources/Licenses/BigInt/LICENSE.md) |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser/tree/6a52f3251125d74daf04fcbd5e6f08a75d074382) | 1.8.2 | Apache 2.0 with Swift Runtime Library Exception | [License](Client/Resources/SSHNotices/swift-argument-parser-LICENSE.txt) |
| [swift-asn1](https://github.com/apple/swift-asn1/tree/298eca20ac3bff311aea140d21ee221f1cc04460) | 1.8.1 | Apache 2.0 | [License](Client/Resources/SSHNotices/swift-asn1-LICENSE.txt) · [Notice](Client/Resources/SSHNotices/swift-asn1-NOTICE.txt) |
| [swift-atomics](https://github.com/apple/swift-atomics/tree/0442cb5a3f98ab802acb777929fdb446bda11a34) | 1.3.1 | Apache 2.0 with Swift Runtime Library Exception | [License](Resources/Licenses/swift-atomics/LICENSE.txt) |
| [swift-collections](https://github.com/apple/swift-collections/tree/c423e344e9d88520855da70b8e51c38624895e8b) | 1.7.8 | Apache 2.0 with Swift Runtime Library Exception | [License](Resources/Licenses/swift-collections/LICENSE.txt) |
| [swift-crypto](https://github.com/apple/swift-crypto/tree/df01f95c89b1e93435419ed15ffd51c9d98293db) | 5.4.0 | Apache 2.0 | [License](Client/Resources/SSHNotices/swift-crypto-LICENSE.txt) · [Notice](Client/Resources/SSHNotices/swift-crypto-NOTICE.txt) |
| [swift-nio](https://github.com/apple/swift-nio/tree/ba59188d8fe2b3ae302e70d8836c62a0d50fc38d) | 2.106.1 | Apache 2.0 | [License](Resources/Licenses/swift-nio/LICENSE.txt) · [Notice](Resources/Licenses/swift-nio/NOTICE.txt) |
| [swift-nio-ssh](https://github.com/apple/swift-nio-ssh/tree/e5c5ca7f3a57d8a5361e8c773c9ef98d8db3ca7e) | 0.15.5 | Apache 2.0 | [License](Client/Resources/SSHNotices/swift-nio-ssh-LICENSE.txt) |
| [swift-nio-ssl](https://github.com/apple/swift-nio-ssl/tree/9a4d939cb1e6870fcf16a0d447e243b0aaf9aa60) | 2.39.1 | Apache 2.0 | [License](Resources/Licenses/swift-nio-ssl/LICENSE.txt) · [Notice](Resources/Licenses/swift-nio-ssl/NOTICE.txt) |
| [swift-nio-transport-services](https://github.com/apple/swift-nio-transport-services/tree/5a9a588ad2b5cb6d563e97ba5640b0ef817eb911) | 1.28.1 | Apache 2.0 | [License](Resources/Licenses/swift-nio-transport-services/LICENSE.txt) |
| [swift-system](https://github.com/apple/swift-system/tree/97add3185a407c9c2a8b5a09578c49bda2706dba) | 1.9.1 | Apache 2.0 with Swift Runtime Library Exception | [License](Resources/Licenses/swift-system/LICENSE.txt) |
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm/tree/7691f85b222a67a66b58499e1b2647443cf0dda7) | 1.18.0 | MIT | [License](Resources/Licenses/SwiftTerm/LICENSE) |

## Additional components

- SwiftNIO includes llhttp. Its [license](Resources/Licenses/llhttp/LICENSE) comes from `Sources/CNIOLLHTTP/LICENSE` in the pinned package.
- Swift System includes a liburing license under `Sources/CSystem/include`. Its [license](Resources/Licenses/liburing/LICENSE) is included for completeness.
- SwiftNIO SSL and Swift Crypto carry BoringSSL sources. Their respective [TLS revision](https://github.com/google/boringssl/blob/f4fa657fc07c4a3741fc0bfd03905d7c84d147af/LICENSE) and [Crypto revision](https://github.com/google/boringssl/blob/d6467d0883ec51ec0a1f91736b0fb45c7ae7268f/LICENSE) have identical license files. A [verbatim copy](Resources/Licenses/BoringSSL/LICENSE) travels with both apps.

## Packaging and development tools

The app bundles include `Contents/Resources/Licenses` and `Contents/Resources/SSHNotices`. Run [the release checks](RELEASE.md) after changing a dependency or its notices. When distributing a build, keep the notices with it.

The isolated tests separately fetch [LibVNCServer](https://github.com/LibVNC/libvncserver/tree/LibVNCServer-0.9.15) and use [AsyncSSH](https://asyncssh.readthedocs.io/), CMake, Ninja and uv. The display test server is a separate executable. It is absent from the app bundles. Consult those projects' terms before distributing test tools.

## Gaps / not covered

The package inventory includes tools and conditional sources. It does not claim that every package component is linked on every architecture. File comparison confirms the supplied license texts and revisions. It cannot establish rights to images or code added by future contributors.
