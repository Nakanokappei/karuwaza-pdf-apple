# Version numbers

One scheme that every store accepts: the App Store, Microsoft Store and Google Play.

## Four numbers

Everything is worked out from `major.minor.patch` and a `build`.

| Number | Range | Raised for |
|---|---|---|
| Major (M) | 0–99 | A large rework. The first store release is 1 |
| Minor (m) | 0–99 | New features |
| Patch (p) | 0–99 | Fixes only |
| Build (b) | 1–99 | Each new upload of the same version. Back to 1 when the version goes up |

People see `M.m.p`. `0.0.x` is not used, because Apple's build number would then begin with 0.

## In each store

| Store | Field | Rule | 0.3.0 build 1 | 1.2.3 build 4 |
|---|---|---|---|---|
| All | Version shown | `M.m.p` | 0.3.0 | 1.2.3 |
| App Store | `CFBundleShortVersionString` (`MARKETING_VERSION`) | `M.m.p` | 0.3.0 | 1.2.3 |
| App Store | `CFBundleVersion` (`CURRENT_PROJECT_VERSION`) | `(M×100+m).p.b` | 3.0.1 | 102.3.4 |
| Google Play | `versionName` | `M.m.p` | 0.3.0 | 1.2.3 |
| Google Play | `versionCode` | `M×1000000 + m×10000 + p×100 + b` | 30001 | 1020304 |
| Microsoft Store | MSIX `Version` | `M.m.(p×100+b).0` | Not possible | 1.2.304.0 |

Raising the version or the build always raises every store's number. The Microsoft Store does not accept a version that begins with 0, so releases there start at 1.0.0. The number of git commits is not used, because it differs between branches and repositories.

## Raising the version

1. Change `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` by the table above.
2. Run `xcodegen generate`.
3. Run `VersionNumberTests`, which fails when the two do not match.
