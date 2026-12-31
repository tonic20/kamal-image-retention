# Changelog

## 0.2.0 — 2026-12-31

- Add an independent build machine limit with registry checks for remote container references.
- Optionally include temporary Kamal builds in retention.
- Support read-only registry access during local cleanup with `--build-only`.
- Add opt-in cleanup of unprefixed local builds and matching short release aliases.

## 0.1.2 — 2026-11-10

- Point the gem homepage to the introductory blog post, keeping source code and changelog links on GitHub.
- Show the installed command name in `kamal-retain-images --help`.
- Added the MIT license and changelog to the gem package.

## 0.1.1 — 2026-11-10

- First release on RubyGems.org. Applications can install the gem by name.
- Documented how to preview cleanup, configure the retention count and run the command after a deployment.

## 0.1.0 — 2026-11-10

- Initial Git release of `kamal-retain-images`. The command previews and removes obsolete release tags for one application on the build machine and in a Kamal-managed Distribution v3 registry.
- Uses Kamal's `retain_containers` setting and preserves named tags and images referenced by existing containers.
