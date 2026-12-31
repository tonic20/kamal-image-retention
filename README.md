# Kamal image retention

Kamal prunes old containers and images on your application servers. A copy of each
release can still take up disk space on the machine that built it and in your
Docker registry. This gem cleans up those copies for one Kamal application at a
time. Run it manually or from a hook after each deploy.

## Installation

Add the gem to the Gemfile you use to run Kamal. It requires Ruby 3.2 or newer
and declares a dependency on Kamal `~> 2.12`.

```ruby
group :deploy, optional: true do
  gem "kamal-image-retention", "~> 0.2.0", require: false
end
```

On the machine where you run deployments, enable the group and install it:

```sh
bundle config set --local with deploy
bundle install
```

The command needs local Docker access and SSH access to Docker on the app hosts.
It reads the image name, registry, hosts and SSH settings from the same Kamal
configuration you use to deploy.

## Preview a cleanup

From the application's Kamal directory, run:

```sh
bundle exec kamal-retain-images -d staging
```

Use your destination name, or omit `-d staging` if you deploy with just
`config/deploy.yml`. Pass `-c FILE` if you keep the base config elsewhere.
The preview counts eligible tags without removing images. Example output for
an application with a supported registry:

```text
registry.example.com/team/app registry {"obsolete_tags":3}
registry.example.com/team/app build machine {"obsolete_tags":2}
```

Here, three registry tags and two local tags are eligible for removal. To apply
the cleanup to the same destination, run:

```sh
bundle exec kamal-retain-images -d staging --apply
```

## What gets kept

The gem keeps the five newest distinct builds tagged with a full Git SHA, ordered
by image creation time. To change the count, set Kamal's existing option in
`config/deploy.yml` or a destination override:

```yaml
retain_containers: 8
```

Images with a named tag such as `stable` and images referenced by running or
stopped containers on the build machine or the configured app hosts are also
kept. For example, if `stable` points to the eighth-newest build and your limit
is five, that build survives alongside the newest five. Shared registry layers
stay available to the other repositories that use them.

## Separate local retention

Preview a two-build local policy without changing the server or registry limit.

```sh
bundle exec kamal-retain-images --keep-local 2 --include-uncommitted
```

Add `--apply --build-only` to remove local tags while leaving the registry
read-only. Use `--apply` alone to clean both. The command still needs SSH access.

With `--keep-local N` (or `KAMAL_RETAIN_LOCAL=N`, minimum 1), a remote
container does not pin the local copy if the managed registry retains the
same tag and image ID. A missing, different or unverified copy keeps the
remote pin. Local containers, including stopped containers, always pin images.

`--include-uncommitted` (or `KAMAL_RETAIN_UNCOMMITTED=1`) also manages
Kamal's full SHA followed by `_uncommitted_` and 16 lowercase hex digits.
Each store keeps its newest N builds and its newest N committed builds.
Other named tags stay protected. Both options are opt-in. BuildKit cache
is outside the scope of this command.

Two optional local settings cover builds created outside Kamal.

- `KAMAL_RETAIN_UNPREFIXED=1` also handles the exact image name without the
  registry prefix. It keeps a separate history and all remote container pins.
- `KAMAL_RETAIN_RELEASE_ALIAS=team/app` removes a local `team/app:release-abcdef0`
  alias only alongside an obsolete full SHA with the same seven-character
  prefix and image ID. An alias in use by a container stays protected.
  Neither setting changes the registry scope.

## Run after each deployment

Add this block to your executable `.kamal/hooks/post-deploy` shell script.
If you are creating the file, start it with `#!/bin/sh` and run
`chmod +x .kamal/hooks/post-deploy` once.

```sh
case "${KAMAL_COMMAND:-}" in
  deploy|redeploy)
    bundle exec kamal-retain-images --apply
    ;;
esac
```

The hook inherits `KAMAL_DESTINATION` from Kamal. Each invocation runs once
and exits. [Kamal hook documentation](https://kamal-deploy.org/docs/hooks/overview/)

## Registry support

Registry cleanup supports a Kamal-managed `kamal-docker-registry` container
running Distribution v3 with a single Docker volume at `/var/lib/registry` and
its default configuration. The registry can run locally on the build machine
or on an app host selected for the deployment. With a hosted registry such as
GHCR, the gem cleans up the build machine and leaves registry retention to the
provider.

When registry cleanup has work to do, pushes and pulls to **all repositories
on that registry** pause during collection. A recent upload defers collection.
If collection is interrupted, rerun with `--apply` from the same build machine
and user account so the gem can read its recovery state.

## Development

```sh
bundle install
bundle exec ruby -Ilib test/retention_test.rb
```

To try a committed revision on one build machine before releasing the gem,
install its library in a private directory. The project's bundle still
supplies Kamal, the executable and all dependencies.

```sh
dest="$HOME/.local/share/kamal-image-retention"
mkdir -p "$dest"
git archive HEAD lib | tar -x -C "$dest"
```

From the application's deployment directory, preview with the same load path
and environment as the hook. Without the local library Ruby loads the bundled
version. Versions before 0.2.0 ignore the two environment variables.

```sh
KAMAL_RETAIN_LOCAL=2 KAMAL_RETAIN_UNCOMMITTED=1 \
  bundle exec ruby -I"$HOME/.local/share/kamal-image-retention/lib" -S kamal-retain-images
```

## Changelog

See the [release history](CHANGELOG.md).

## License

[MIT License](LICENSE.txt)

## Author

Built by [Anton Kopylov](https://www.kopylov.net).
