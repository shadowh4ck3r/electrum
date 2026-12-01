Two main ways to responsibly report security issues privately:

1. (preferred) if you have a GitHub account, use the built-in
  ["Report a vulnerability"](https://github.com/spesmilo/electrum/security/advisories/new)
  flow, or
2. you can send an email to the addresses listed below.
  (Not for support. Support requests will be *ignored*.)

If using email, please send any report to *all* emails listed here.

| Name        | Email                                  | GPG fingerprint                                   |
|-------------|----------------------------------------|---------------------------------------------------|
| ThomasV     | thomasv [AT] electrum [DOT] org        | 6694 D8DE 7BE8 EE56 31BE D950 2BD5 824B 7F94 70E6 |
| SomberNight | somber.night [AT] protonmail [DOT] com | 4AD6 4339 DFA0 5E20 B3F6 AD51 E7B7 48CD AF5E 5ED9 |

These GPG public keys can be found in the Electrum git repository,
in the top-level `pubkeys` folder.

Please also include what name we should use for you when giving credit for the report.

## Electrum for iOS (Toolsbrain Edition)

Problems that are specific to the iOS app (SwiftUI front end, `electrum/gui/ios_bridge/`,
`contrib/ios/`, release builds) are **not** Electrum core bugs. Please do not report them to the
upstream Electrum maintainers listed above. Report them privately through this fork's
["Report a vulnerability"](https://github.com/shadowh4ck3r/electrum/security/advisories/new) form.

Never post wallet files, seed phrases, private keys or passwords in issues, even redacted screenshots.
Release `.ipa` files are published together with a `.sha256` checksum; verify it before installing.
