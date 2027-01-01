# Snowdrift · release and test records

The Mac 1.3.0 release combines settings, weather and living snowmen with the
owner's approved snowball replacement. Windows release work is postponed until
the HP laptop is available; the Windows replacement is not included in this
Mac release commit.

- [Mac release checks and package hash](macos-1.3.md) · local package tests and application CI passed
- [Mac 1.3.0 release notes](macos-1.3-release-notes.md)
- [Building, checking and publishing](development.md)
- [Accepted snowball design and runtime cost review](snowball-study-v3.md)
- [Offline animation comparison](previews/snowball-study-v3.html)
- [Earlier Mac feature work](phase-3.md) and [living snowmen](living-snowmen.md)
- [Earlier Windows tests](windows-phase-1.md) and [Windows plan](windows-plan.md)

The earlier Mac draft targeted `eec94cb` and did not include the new snowball art
or motion. Its asset hash is retained as history in the Mac test report. The
replacement ZIP has its own hash and must be checked after extraction.

Both native ports were updated and tested in the development checkout during
the design exercise. This platform-specific release includes the Mac
implementation and shared artwork sources. Its Windows sources and packed atlas
remain at the previous Mac release base; Windows changes will be integrated and
checked in a separate release. The detailed December/OpenCode and HP handoff
remains in the owner's development checkout.
