# Distributing the native helper

Mac Use 0.2.0 ships the Node server and the Swift sources on npm. On first use it builds two executables with the user's Xcode Command Line Tools. An npm upgrade that changes either source builds a new pair. Users still manage Accessibility and Screen Recording in the context that launches the server.

## Proposed signed distribution

The next packaging tier would let a user install a prebuilt helper without Xcode. It needs a maintainer with an Apple Developer Program team, a Developer ID Application certificate and private key, and credentials for Apple's notary service. The following work can land in three pull requests.

1. **Bundle the two executables.** Build a universal app or provide an explicitly labeled artifact for each supported architecture. Put both executables under `Mac Use Helper.app/Contents/MacOS/` so screenshot capture can find its sibling. Give the bundle a persistent identifier and increment its bundle version for each release. Launch the main executable directly as a subprocess with the existing newline-delimited JSON protocol. Add a protocol-version handshake and a clear error for incompatible server/helper versions.
2. **Sign and notarize a disk image.** Build on a macOS release runner. Sign nested code first, then the app, using Developer ID Application, hardened runtime and a secure timestamp. Verify signatures, make and sign the DMG, and submit it with `xcrun notarytool submit … --wait`. Inspect the notary log. After acceptance, staple and validate the ticket on the DMG. Assess the app with Gatekeeper on a clean Mac after downloading it with quarantine intact. Keep signing credentials in the release environment. [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
3. **Ship and test the transition.** Attach the tested DMG and its SHA-256 checksum to the matching GitHub Release. Users drag the app to Applications and install the matching npm package for MCP. Add explicit selection of the installed helper, verify its signature and expected team identity, and show which executable `check_permissions` inspected. Retain the source-build route for developers. Test a fresh install, upgrade and rollback on each supported architecture. Recheck both grants across Terminal and a desktop MCP host, with the previous unsigned helper and after updating the signed build. Document when macOS asks for consent again.

Release the signed tier once the downloaded artifact passes those checks. This npm release contains the source-build path.
