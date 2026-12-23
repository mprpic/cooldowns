# Dependency Cooldowns

Compromised packages are unfortunately a regular occurrence in today's world. If attackers manage to steal a publish
token or take over a maintainer account, they can push a malicious version of a package to a package registry, and
anyone who installs it during the next few hours may end up compromising their system. Some recent examples:

- **August 2026, npm:** the [ChainDrop worm](https://www.stepsecurity.io/blog/chaindrop-npm-worm) hijacked `keyv`
  (about 150 million weekly downloads) and used publish tokens stolen from its first victims to spread to 444 packages
  and over 2,200 malicious versions in a single morning. npm started unpublishing about an hour after the first poisoned
  release, but the worm kept propagating for roughly four hours.
- **August 2026, crates.io:**
  [arrayref](https://www.stepsecurity.io/blog/arrayref-rust-crate-supply-chain-attack) (245 million downloads) got a
  new version whose build script downloaded and ran malware at compile time, so `cargo build` alone was enough to get
  infected. It was removed 86 minutes after publication.
- **March 2026, PyPI and npm:**
  [LiteLLM](https://www.herodevs.com/blog-posts/the-litellm-supply-chain-attack-what-happened-why-it-matters-and-what-to-do-next)
  harvested cloud credentials and SSH keys for about two hours, the
  [Telnyx Python SDK](https://socket.dev/blog/telnyx-python-sdk-compromised) shipped backdoors triggered at import
  time, and [axios](https://www.stepsecurity.io/blog/axios-compromised-on-npm-malicious-versions-drop-remote-access-trojan)
  dropped a remote access trojan via an injected dependency, live for 2–3 hours before npm pulled it.

Anyone who ran `pip install`, `npm install`, or `cargo build` while the malicious packages were available could have
infected their system and potentially exposed sensitive data to the attackers. That's the inherent risk of always
resolving to the latest version of a package at install time. Dependency cooldowns are a relatively simple fix to
prevent this from happening: tell your package manager to ignore any version that hasn't existed for at least N days.
Security researchers and automated scanners catch most compromised packages within hours or days of publication. A
cooldown just makes sure you're not the one who installs it before they do.

## Does it actually work?

[An analysis of ten prominent supply chain attacks](https://blog.yossarian.net/2025/11/21/We-should-all-be-using-dependency-cooldowns)
found that eight had exploitation windows under one week.
All but one lasted under two weeks. Attackers move fast after compromising a project, but they also get caught fast.
A three-day cooldown would have blocked most of these.
In the [August 2025 Nx npm attack](https://socket.dev/blog/nx-packages-compromised), malicious code exfiltrated credentials
within a 4–5 hour window before the package was pulled. The LiteLLM compromise mentioned above also had a window of only
a few hours (first detected at 10:39 UTC, quarantined on PyPI at 13:38 UTC).

That's roughly an 80-90% reduction in exposure for a simple config change (if the package manager of your choice
supports the cooldown feature, see below). All native implementations enforce cooldowns on transitive dependencies too,
not just the packages you directly install.

Other major vendors also support this approach. GitHub also made a three-day cooldown the Dependabot default
in July 2026, explaining that it gives
[detection signals time to surface](https://github.blog/security/supply-chain-security/disrupting-supply-chain-attacks-on-npm-and-github-actions/)
before a malicious release reaches your project. Palo Alto Networks' Unit 42
[recommends blocking any version published within the last 24 to 72 hours](https://unit42.paloaltonetworks.com/monitoring-npm-supply-chain-attacks/),
since most malicious packages are identified and removed within that window. And Semgrep
[rolled out a one-week cooldown across its whole organization](https://semgrep.dev/blog/2026/rolling-out-dependency-cooldowns-org-wide/),
reporting "a surprisingly large security benefit with very little developer friction".

All examples below use a three-day cooldown. Pick whatever number you're comfortable with; even one day makes a real
difference.

## Python Ecosystem

### uv

[uv](https://docs.astral.sh/uv/) added support for relative durations to its `exclude-newer` setting in version 0.9.17.
It supports several timestamp and duration formats. For example, the following installation command of package `foo`
will ignore any versions of this package that are newer than three days:

```bash
uv pip install --exclude-newer '3 days' foo
```

To make this applicable to all `uv` commands that install packages, add the following to your `~/.config/uv/uv.toml`:

```toml
exclude-newer = "3 days"
```

Or as an environment variable:

```bash
export UV_EXCLUDE_NEWER="3 days"
```

For project-level config in `pyproject.toml`:

```toml
[tool.uv]
exclude-newer = "3 days"
```

uv also supports per-package overrides via `exclude-newer-package`. Each entry takes the same value types as
`exclude-newer` (an RFC 3339 timestamp, a friendly duration, or an ISO 8601 duration) or `false`, which exempts the
package from the cooldown entirely. To exempt a specific package (e.g. to pull an urgent security fix), set it to
`false` in your `pyproject.toml` or `uv.toml`:

```toml
[tool.uv]
exclude-newer = "3 days"
exclude-newer-package = { setuptools = false }
```

The same override can be passed on the command line (once per package), which is the better choice for a one-off fix
because nothing is left behind in a config file:

```bash
uv pip install --exclude-newer-package setuptools=false setuptools==78.1.1
```

There is no environment variable equivalent. Note that a timestamp override (e.g. `django = "2026-08-05T00:00:00Z"`)
is a fixed cutoff, not a rolling window: once the global cooldown has caught up, it keeps blocking every later release
of that package. Remove overrides once the fix is installed.

Refer to [uv documentation](https://docs.astral.sh/uv/reference/settings/#exclude-newer) for more information about this
configuration setting.

### pip

pip 26.1 (released April 2026) supports ISO 8601 duration format for the `--uploaded-prior-to` option. For example,
the following installation command will ignore any versions of package `foo` that are newer than three days:

```bash
pip install --uploaded-prior-to P3D foo
```

As an environment variable (applies to all `pip install`, `pip download`, and `pip wheel` commands):

```bash
export PIP_UPLOADED_PRIOR_TO="P3D"
```

Or in `~/.config/pip/pip.conf`:

```ini
[install]
uploaded-prior-to = P3D
```

pip does not support per-package exemptions. To bypass the cooldown for an urgent fix, install the specific package
in a separate command with the environment variable unset:

```bash
env -u PIP_UPLOADED_PRIOR_TO pip install setuptools==78.1.1
```

If you use the shell wrapper function from the [pip < 26.1](#pip-261) section, call `command pip` directly to bypass it.

See [pip documentation](https://pip.pypa.io/en/stable/cli/pip_install/#cmdoption-uploaded-prior-to) for more information
about this configuration option.

Tools built on pip inherit this too: `pip-compile` (from [pip-tools](https://pip-tools.readthedocs.io/)) exposes
`--uploaded-prior-to` as a passthrough option and honors `PIP_UPLOADED_PRIOR_TO` (requires pip >= 26.0).

#### pip < 26.1

Older pip versions (26.0) only accept absolute timestamps for `--uploaded-prior-to`. Since absolute timestamps go
stale, you need to compute them dynamically. One option is a shell wrapper in your `~/.bashrc` (or a shell RC file of
your choice):

```bash
pip() {
    local pip_major
    pip_major=$(command pip --version 2>/dev/null | awk '{ split($2, a, "."); print a[1]; exit }')

    case "$1" in
        install|download|wheel)
            if [[ "${pip_major:-0}" -ge 26 ]]; then
                local cutoff
                cutoff=$(date -u -d '3 days ago' '+%Y-%m-%dT%H:%M:%SZ')
                command pip "$1" --uploaded-prior-to "$cutoff" "${@:2}"
            else
                echo "warning: pip ${pip_major:-unknown} does not support --uploaded-prior-to (need >= 26), skipping cooldown" >&2
                command pip "$@"
            fi
            ;;
        *)
            command pip "$@"
            ;;
    esac
}
```

Alternatively, you can set an absolute date in `~/.config/pip/pip.conf` and update it automatically with a cron job
(see Seth Larson's [blog post](https://sethmlarson.dev/pip-relative-dependency-cooling-with-crontab) covering this
approach).

`~/.config/pip/pip.conf`:

```ini
[install]
uploaded-prior-to = 2026-03-27
```

`/usr/local/bin/pip-dependency-cooldown`:

```python
#!/usr/bin/python3
import datetime, sys, os, re


def main() -> int:
    pip_conf = os.path.abspath(os.path.expanduser(sys.argv[1]))
    days = int(sys.argv[2])

    with open(pip_conf, "r") as f:
        pip_conf_data = f.read()

    uploaded_prior_to_re = re.compile(
        r"^uploaded-prior-to\s*=\s*2[0-9]{3}-[0-9]{2}-[0-9]{2}$", re.MULTILINE
    )

    new_date = (datetime.date.today() - datetime.timedelta(days=days)).strftime("%Y-%m-%d")
    pip_conf_data = uploaded_prior_to_re.sub(f"uploaded-prior-to = {new_date}", pip_conf_data)

    with open(pip_conf, "w") as f:
        f.write(pip_conf_data)
    return 0


if __name__ == "__main__":
    sys.exit(main())
```

Hourly cronjob:

```crontab
0 * * * * /usr/local/bin/pip-dependency-cooldown ~/.config/pip/pip.conf 3 2>&1 | logger -t pip-dependency-cooldown
```

### pipenv

[pipenv](https://pipenv.pypa.io/) added the `cool-down-period` setting in version 2026.6.2. It is configured in the
`[pipenv]` section of the project's `Pipfile` and accepts a duration string in the form `<N>d` (days). For example, to
apply a three-day cooldown:

```toml
[pipenv]
cool-down-period = "3d"
```

Under the hood, pipenv passes this value to pip's `--uploaded-prior-to` flag during resolution. The filtering only works
against indexes that expose upload-time metadata via the Simple Repository API; when the index does not provide it, the
setting is accepted but has no filtering effect (see [Private PyPI registries](#private-pypi-registries)).

There is no environment variable equivalent and no per-package bypass. To install a specific package without the
cooldown, temporarily remove the setting from the Pipfile or install the package directly with pip.

### pipx

[pipx](https://pipx.pypa.io/) added a `--cooldown DAYS` option in version 1.16.0. It works on the `install`,
`install-all`, `inject`, `upgrade`, `upgrade-all`, and `run` commands, and is translated for whichever backend pipx
uses (`--uploaded-prior-to` for pip, `--exclude-newer` for uv, which needs uv 0.9.17 or newer):

```bash
pipx install --cooldown 3 httpie
```

Since 1.17.0, the `PIPX_COOLDOWN` environment variable sets a default for all of those commands:

```bash
export PIPX_COOLDOWN=3
```

An explicit `--cooldown` takes precedence over the environment variable, so `--cooldown 0` disables the cooldown for a
single command. There is no per-package bypass. See the
[pipx documentation](https://pipx.pypa.io/latest/how-to/dependency-cooldown.html) for more information.

### poetry

poetry added the
[`solver.min-release-age`](https://python-poetry.org/docs/configuration/#solvermin-release-age) setting in 2.4.0.
To set it globally, execute:

```bash
# Set a global minimum release age of 3 days
poetry config solver.min-release-age 3
```

Or use the following environment variable:

```bash
export POETRY_SOLVER_MIN_RELEASE_AGE=3
```

To set it for a single project, add the following to a `poetry.toml` file next to your `pyproject.toml` (the setting
does not work in `pyproject.toml` itself):

```toml
[solver]
min-release-age = 3
```

To exempt specific packages from the cooldown (e.g. for an urgent CVE fix):

```bash
poetry config solver.min-release-age-exclude "setuptools,requests"
```

Or via environment variable:

```bash
export POETRY_SOLVER_MIN_RELEASE_AGE_EXCLUDE="setuptools,requests"
```

You can also exempt all packages from a specific source (useful for private registries):

```bash
poetry config solver.min-release-age-exclude-source "private-repo"
```

If the package registry does not expose upload times for a release, `poetry` fails open and will allow a release to be installed.
See [Private PyPI registries](#private-pypi-registries).

### PDM

[PDM](https://pdm-project.org/) added support for `exclude-newer` in the `[tool.pdm.resolution]` table of
`pyproject.toml` in version 2.26.9. It accepts a relative duration (`7d`, `12h`, `3w`) or an absolute UTC date or
timestamp. For a three-day cooldown:

```toml
[tool.pdm.resolution]
exclude-newer = "3d"
```

To set it globally for all projects (written to PDM's user config, PDM 2.27.0+), run:

```bash
pdm config strategy.exclude-newer 3d
```

Add `--local` to scope it to the current project's `.pdm.toml` instead. The same value can also be passed per-command
via `pdm lock --exclude-newer 3d`. There is no environment variable equivalent.

PDM 2.29.1 added per-package overrides in the `[tool.pdm.resolution.exclude-newer-override]` table. An override
accepts the same formats as `exclude-newer`, or `false` to exempt the package from the cooldown entirely:

```toml
[tool.pdm.resolution]
exclude-newer = "3d"

[tool.pdm.resolution.exclude-newer-override]
setuptools = false
```

Overrides can also be passed per-command via `pdm lock --exclude-newer-override setuptools=false`. PDM fails closed:
a distribution whose index entry lacks an `upload-time` field is treated as unavailable unless its override is
`false`.

### conda

[conda 26.9.0](https://github.com/conda/conda/releases/tag/26.9.0) added an `exclude_newer` setting and a matching
`--exclude-newer` flag for `conda create`, `install`, and `update`. It accepts a compact duration (`7d`, `3d12h`,
`1w`), an ISO 8601 duration (`P7D`), an RFC 3339 timestamp, a `YYYY-MM-DD` date, or a number of seconds.

Only the classic solver supports the cutoff so far. With the default rattler solver (libmamba before 26.10.0), or with
libmamba, conda refuses to run and reports that the solver does not support `--exclude-newer`. Support for both is
still in review ([conda-libmamba-solver#905](https://github.com/conda/conda-libmamba-solver/pull/905),
[conda-rattler-solver#49](https://github.com/conda/conda-rattler-solver/pull/49)). Until then, you can switch to the
classic solver to use a cooldown. The classic solver is much slower than the default solver. An environment with many
dependencies can take a very long time to solve, or fail to solve at all. Add both settings to your `.condarc`:

```yaml
solver: classic
exclude_newer: 3d
```

The same can be done for a single command with `conda install --solver=classic --exclude-newer 3d <package>`.

Per-package overrides go under `exclude_newer_package`, and per-channel cutoffs under `channel_settings`. Set a
package or channel to `false` to exempt it from the cooldown entirely:

```yaml
exclude_newer_package:
  openssl: false
channel_settings:
  - channel: my-internal-channel
    exclude_newer: false
```

conda fails open: it uses the channel's `indexed_timestamp` for a package, falling back to its build timestamp, and
records with neither remain installable. See the
[settings docs](https://docs.conda.io/projects/conda/en/latest/user-guide/configuration/settings.html) for more
information.

#### micromamba

[micromamba 2.10.0](https://github.com/mamba-org/mamba/releases/tag/2.10.0) (2026-10-23) enforces the same cutoff for
`micromamba create`, `install`, and `update`. It uses the same `exclude_newer` and `exclude_newer_package` keys,
accepts compact durations (`7d`), ISO 8601 durations (`P7D`), and dates (`2026-10-20`), and reads the keys from either
`.mambarc` or `.condarc`:

```yaml
exclude_newer: 3d
exclude_newer_package:
  openssl: false
```

The same setting can be written with `micromamba config set exclude_newer 3d`, or exported as `MAMBA_EXCLUDE_NEWER="3d"`
(`CONDA_EXCLUDE_NEWER` also works). For a single command, pass the flags directly:

```bash
micromamba install --exclude-newer 3d <package>
micromamba install --exclude-newer 3d --exclude-newer-package '{openssl: false}' openssl
```

### pixi

[pixi](https://pixi.prefix.dev/latest/) added support for relative durations to its `exclude-newer` setting in version
[0.67.0](https://github.com/prefix-dev/pixi/releases/tag/v0.67.0). It accepts
[three formats](https://pixi.prefix.dev/v0.69.0/reference/pixi_manifest/#exclude-newer-optional) for `exclude-newer`:

- an RFC 3339 timestamp (e.g. `2023-10-01T00:00:00Z`),
- a `YYYY-MM-DD` date (e.g. `2026-03-30`, interpreted as the start of the following day in UTC,
  so `2026-03-31T00:00:00Z`), or
- a relative duration (e.g. `7d`, `1h30m`, `30m`; anything the
  [`humantime`](https://docs.rs/humantime/) crate accepts, relative to solve time).

For project-level config, set the following in your `pixi.toml` file:

```ini
[workspace]
exclude-newer = "3d"
```

Since [0.84.0](https://github.com/prefix-dev/pixi/releases/tag/v0.84.0), packages are exempted from the cooldown
with `exemptions`, written under `[workspace]` alongside a `cutoff`. A conda exemption takes a version spec, so you
can let through only the release you vetted, or `"*"` for every release of a package. PyPI exemptions go under
`pypi-exclude-newer` and only accept `"*"` for now:

```ini
[workspace]
pypi-exclude-newer = { exemptions = { torch = "*" } }

[workspace.exclude-newer]
cutoff = "3d"

[workspace.exclude-newer.exemptions]
polars = "==1.43.1"
```

`pixi workspace exclude-newer exempt polars==1.43.1` adds an exemption without editing the manifest (pass `--pypi` for
PyPI packages). The older top-level `[exclude-newer]` and `[pypi-exclude-newer]` tables of per-package cutoffs are
deprecated and will be removed.

For more advanced settings (e.g. per-channel overrides), the
[docs](https://pixi.prefix.dev/latest/security/#2-delay-fresh-uploads-with-exclude-newer) describe how to allow
trusted internal channels or urgent fixes.

### Private PyPI registries

If the registry does not expose upload times for a release, `uv`, `pip`, and `pdm` will fail closed and reject to install
a package whose version would have been excluded, while `poetry` fails open and will allow that version to be installed.

Since uv 0.11.5, you can set `exclude-newer` per index to relax the cooldown for an internal registry, or set it to
`false` to disable the cutoff for an index that doesn't expose upload times, while keeping it for PyPI. Per-package
`exclude-newer-package` overrides still take precedence:

```toml
[[tool.uv.index]]
name = "internal"
url = "https://internal.example.com/simple"
exclude-newer = false
```

Upload times are only supported by the JSON-version of the PyPI Simple API, so tools that only support the HTML format
do not support upload times. For example, in JFrog Artifactory settings you have to enable the PyPI Simple JSON API,
which is only available as of Artifactory 7.139.1 (SaaS, February 2026) or 7.146 (self-hosted, April 2026).

## JavaScript Ecosystem

### npm (JavaScript/Node.js)

npm added the `min-release-age` cooldown option in version 11.10.0. To set it globally, execute:

```bash
npm config set min-release-age=3 # days
```

Or set the following in your project's `.npmrc`:

```ini
min-release-age = 3 # days
```

Or use the following environment variable:

```bash
export NPM_CONFIG_MIN_RELEASE_AGE=3 # days
```

npm gives environment variables precedence over both project and user `.npmrc` files, so this overrides any
`min-release-age` value set in a project's `.npmrc`.

`npm` chose to use a unit that represents the number of days that a release must be
available before it will be considered for installation. In true JavaScript fashion, the other JS package managers chose
completely different units of time.

npm added `min-release-age-exclude` for per-package exemptions in version 11.17.0. The value
accepts package names or [minimatch](https://www.npmjs.com/package/minimatch) glob patterns. In your `.npmrc`:

```ini
min-release-age = 3
min-release-age-exclude[] = @myorg/*
min-release-age-exclude[] = my-internal-pkg
```

Only the named package is exempt; its transitive dependencies still follow the release-age policy unless they also
match a pattern. To temporarily disable the cooldown for an entire install (e.g. on npm releases that predate
`min-release-age-exclude`), pass `--min-release-age=0` on the command line.

See [npm documentation](https://docs.npmjs.com/cli/v12/using-npm/config#min-release-age) for more information.

### pnpm (JavaScript/Node.js)

pnpm added cooldown support via `minimumReleaseAge` in version 10.16.0. The value represents the number of minutes a
release must be available before it is installed. The configuration approach differs between v10 and v11.

#### pnpm v11+

Since v11, a default cooldown of 1440 minutes (one day) is enabled out of the box. All non-authentication settings
belong in `pnpm-workspace.yaml` (`.npmrc` is reserved for authentication only). To increase the cooldown to three days:

```yaml
minimumReleaseAge: 4320 # 3 days
```

You can exclude specific packages from the cooldown:

```yaml
minimumReleaseAgeExclude:
- webpack
- react
```

Two related settings are worth knowing about:

- `minimumReleaseAgeStrict` controls what happens when no version in the requested range is old enough. When `true`, the
  install fails. When `false`, pnpm installs a version that is too new. The default is `true` if you set
  `minimumReleaseAge` yourself, and `false` if you rely on the built-in one-day cooldown. In pnpm 11.0.0 to 11.0.3 and
  12.0.0 to 12.2.x, the default is always `false`, so set it to `true` yourself.
- `minimumReleaseAgeIgnoreMissingTime` (default `true`) makes pnpm fail open for registries that don't return publish
  times.

See the [pnpm documentation](https://pnpm.io/settings/dependency-resolution#minimumreleaseage) for these and other
related settings.

#### pnpm v10

The default cooldown in v10 is 0 (disabled). To enable a three-day cooldown, add the following to your project's
`.npmrc`:

```ini
minimum-release-age=4320
```

Alternatively, you can configure it in `pnpm-workspace.yaml` using the camelCase form shown in the v11 section above.
The exclude list (`minimumReleaseAgeExclude`) requires `pnpm-workspace.yaml`.
See [pnpm v10 documentation](https://pnpm.io/10.x/settings#minimumreleaseage) for more information.

### Yarn (JavaScript/Node.js)

Yarn added support for cooldowns via the `npmMinimalAgeGate` configuration option in version 4.10.0, and since
version 4.15.0 a one-day (`1d`) gate is applied by default. In your `.yarnrc.yml` file, add:

```yaml
npmMinimalAgeGate: "3d"
```

To exempt trusted packages:

```yaml
npmMinimalAgeGate: "3d"
npmPreapprovedPackages:
  - typescript
  - eslint
```

More information can be found in [yarn documentation](https://yarnpkg.com/configuration/yarnrc#npmMinimalAgeGate).

### Bun (JavaScript/Node.js)

Bun supports cooldowns with the `minimumReleaseAge` configuration option in `bunfig.toml`, first introduced in version
1.3. This time the value is specified in seconds:

```toml
[install]
minimumReleaseAge = 259200 # 3 days
```

To exempt specific packages from the cooldown:

```toml
[install]
minimumReleaseAge = 259200 # 3 days
minimumReleaseAgeExcludes = ["@types/node", "typescript"]
```

For more information, see [bun documentation](https://bun.com/docs/pm/cli/install#minimum-release-age).

### Deno (JavaScript/TypeScript)

Deno added support for cooldowns in version 2.6, and since version 2.9 a 24-hour cooldown is enabled by default
(overridden by any explicit configuration). The age can be specified as a number of minutes, an ISO 8601
duration (e.g. `P3D` for three days), or an RFC 3339 absolute timestamp. In your `deno.json` file, you can configure
it with:

```json
{
  "minimumDependencyAge": "P3D"
}
```

Or use the `--minimum-dependency-age` flag:

```bash
deno install --minimum-dependency-age=P3D
deno update --minimum-dependency-age=P3D
deno outdated --minimum-dependency-age=P3D
```

To exempt specific packages from the cooldown, use the object form:

```json
{
  "minimumDependencyAge": {
    "age": "P3D",
    "exclude": ["npm:@mycompany/cli", "jsr:@mycompany/lib"]
  }
}
```

Since Deno 2.8, `min-release-age` in an `.npmrc` file is honored too, which is convenient when the same `.npmrc` is
shared between npm and Deno tooling. Unlike the Deno-native settings, the npm key only accepts a whole number of days.

See [deno documentation](https://docs.deno.com/runtime/packages/supply_chain/) for more information.

### npm-check-updates (JavaScript/Node.js)

[npm-check-updates](https://github.com/raineorshine/npm-check-updates) (`ncu`) bumps the version ranges in
`package.json` rather than installing packages, so it needs its own cooldown to avoid pointing a range at a
freshly published version. It added a `--cooldown` option in version 18.2.0. The value is a number of days or, since
19.4.0, a string with a unit (`7d`, `12h`, `30m`):

```bash
npx npm-check-updates --cooldown 3
```

Since 20.0.0, `ncu` picks up the cooldown from the active package manager's own configuration (`min-release-age` for
npm, `minimumReleaseAge` for pnpm, `npmMinimalAgeGate` for Yarn), so a package manager cooldown covers it with no
extra flags. Since 22.0.0, a package whose latest version is inside the cooldown window falls back to the newest
version that passes it instead of being skipped. For per-package control, `cooldown` accepts a predicate function in
`.ncurc.js` (19.1.0+). See the
[cooldown documentation](https://github.com/raineorshine/npm-check-updates#cooldown) for details.

## Rust Ecosystem

### Cargo

Cargo supports cooldowns natively since Rust 1.100 (released 2026-11-12), implementing
[RFC 3923](https://rust-lang.github.io/rfcs/3923-cargo-min-publish-age.html). When resolving dependencies, Cargo
ignores versions published more recently than the configured minimum age, unless they are already in `Cargo.lock`.
Set it globally in `~/.cargo/config.toml`:

```toml
[registry]
global-min-publish-age = "3 days"
```

Or with an environment variable:

```bash
export CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE="3 days"
```

For project-level config, put the same setting in `.cargo/config.toml` at the root of your project. Cargo reads it
when run from that directory or any directory below it.

Values are an integer followed by `seconds`, `minutes`, `hours`, `days`, `weeks`, or `months`, or `"0"` (the default)
to disable the cooldown. To use a different value for an alternate registry, set
`registries.<name>.min-publish-age`, which overrides the global setting for that registry. See the
[configuration reference](https://doc.rust-lang.org/stable/cargo/reference/config.html#registryglobal-min-publish-age)
for details.

The cooldown relies on the `pubtime` field that the registry records in its index for each version (supported by
Cargo since 1.94). Versions without a `pubtime` are not held back, so a registry that doesn't provide it gets no
protection. crates.io records `pubtime` for every new release, so the cooldown is effective there, although some
older versions may still lack it.

There is no per-crate exemption. To bypass the cooldown for a single update, for example to pull in a security fix,
allow recent versions for one command and pin the exact version you want:

```bash
CARGO_RESOLVER_INCOMPATIBLE_PUBLISH_AGE=allow cargo update -p openssl --precise <fixed-version>
```

This sets `resolver.incompatible-publish-age` (default `deny`) to `allow` for that run only. It disables the age
check for the whole resolve, not just the named crate, so any dependencies the update pulls in or bumps are not
checked either, and later runs keep whatever was locked in `Cargo.lock`. Without `--precise`, the update would take
the newest version even if it was published minutes ago. Review the `Cargo.lock` diff before committing it.

`cargo install` doesn't apply the cooldown to the crate it installs, so pin a version older than your cooldown
(`cargo install foo@1.2.3`). Since 1.100, Cargo builds it with the dependency versions from the crate's packaged
`Cargo.lock` by default, and `--locked` no longer changes that. If the crate was published without a `Cargo.lock`,
Cargo resolves the newest dependency versions instead, and doesn't apply the cooldown to them either.

On toolchains older than 1.100, the third-party [`cargo-cooldown`](https://crates.io/crates/cargo-cooldown) crate
reads the same `CARGO_REGISTRY_GLOBAL_MIN_PUBLISH_AGE` variable (since 0.3.1), but it is a subcommand, so you must
run `cargo cooldown <command>` instead of `cargo <command>`.

## Ruby Ecosystem

### Bundler

[Bundler](https://bundler.io/) introduced a native cooldown feature in version 4.0.13. The cooldown value is always a
non-negative integer number of days (a string, float, negative number, or array is rejected). For example, to apply a
three-day cooldown to a single command:

```bash
bundle install --cooldown 3
```

The `--cooldown` flag is supported by the `install`, `update`, `add`, and `outdated` commands, and since 4.0.18 also
by `lock` and `cache`.

To set it for the current project, execute:

```bash
bundle config set cooldown 3
```

Or globally for all projects:

```bash
bundle config set --global cooldown 3
```

You can also declare a cooldown per-source directly in the `Gemfile`:

```ruby
source "https://rubygems.org", cooldown: 3
```

Or use the following environment variable:

```bash
export BUNDLE_COOLDOWN=3
```

When multiple settings apply, the override hierarchy is: command-line flag > configuration setting > per-source
`Gemfile` declaration. Passing `--cooldown 0` disables the cooldown for all gems in that run:

```bash
bundle install --cooldown 0
```

There is no per-gem exemption, but you can set a per-source override in the `Gemfile` to exempt all gems from a
specific source (e.g. a private registry):

```ruby
source "https://gems.internal.example.com", cooldown: 0 do
  gem "internal-tool"
end
```

Since Bundler 4.1.0, a `:cooldown:` setting in `~/.gemrc` raises this per-source value too, so `cooldown: 0` only
exempts a source when gemrc sets no cooldown.

Bundler fails open: it only holds back versions it can prove are too new. Versions lacking a `created_at` timestamp
(older servers, v1-format registries, some private gems) remain resolvable. See the
[RubyGems blog announcement](https://blog.rubygems.org/2026/06/03/cooldown-let-new-gems-be-vetted.html) for more
information.

[RubyGems 4.1.0](https://blog.rubygems.org/2026/11/16/4.1.0-released.html) extends the cooldown to the `gem` command
itself. `gem install`, `gem update` (including `--system`), and `gem outdated` accept `--cooldown DAYS`, and
the `:cooldown:` setting in `~/.gemrc` sets a default:

```bash
gem install rails --cooldown 3
```

Since 4.1.0, `gem` and `bundle` also read each other's settings (`:cooldown:` in gemrc and `BUNDLE_COOLDOWN`), with the
longer value applying, so a cooldown configured for one tool covers the other. A configured `0` does not switch off the
other tool's cooldown; only `--cooldown 0` bypasses both. Like Bundler, `gem` never excludes versions without a known
publish time.

## Elixir Ecosystem

### Hex

[Hex](https://hex.pm/) introduced a built-in cooldown feature in version
[2.5.0](https://github.com/hexpm/hex/releases/tag/v2.5.0), merged in
[pull request #1160](https://github.com/hexpm/hex/pull/1160). The `cooldown` config key accepts duration strings
in the form `<N>d` (days), `<N>w` (weeks), or `<N>mo` (months). To set a global three-day cooldown:

```bash
mix hex.config cooldown 3d
```

Or as an environment variable:

```bash
export HEX_COOLDOWN="3d"
```

For project-level configuration in `mix.exs`:

```elixir
def project do
  [
    # ...
    hex: [cooldown: "3d"]
  ]
end
```

To exclude specific repositories from the cooldown (useful when an organization publishes hotfixes to its own repo):

```bash
mix hex.config cooldown_exclude_repos hexpm:myorg
```

Or as an environment variable (comma-separated):

```bash
export HEX_COOLDOWN_EXCLUDE_REPOS="hexpm:myorg"
```

In `mix.exs`, the same setting takes a list: `hex: [cooldown_exclude_repos: ["hexpm:myorg"]]`. To disable the cooldown
for a single run, set `HEX_COOLDOWN=0`.

Hex fails open: releases without a `published_at` timestamp (legacy registry data, repos that haven't rebuilt their
index) remain resolvable, and an invalid duration (such as `72h`) prints a warning and disables the cooldown. The
cooldown only filters versions being resolved: dependencies installed from `mix.lock` are not affected and a locked
version stays allowed, but `mix deps.update` still holds back newer releases. If a locked version has a security
advisory, the cooldown is lifted for that package and its direct dependencies, in the repository it's locked from.
Since [2.5.2](https://github.com/hexpm/hex/releases/tag/v2.5.2), a retired locked version no longer lifts it.

## Scala / JVM Ecosystem

### Scala Steward

[Scala Steward](https://github.com/scala-steward-org/scala-steward) is a bot that opens dependency update
PRs for JVM projects. Despite its name, it works with multiple build tools (Maven, Mill, sbt, and Scala CLI).
It added a cooldown feature in version 0.38.0, with more detailed configuration in 0.38.1.
Cooldowns are configured per-repository in a `.scala-steward.conf` file at the root of the project:

```properties
updates.cooldown = {
  minimumAge = "3 days"
}
```

Scala Steward calculates a version's age from when it first observed the version, and ignores updates
younger than `minimumAge`.

You can also override the cooldown for specific dependencies via `dependencyOverrides`:

```properties
updates.cooldown = {
  minimumAge = "3 days"
}

dependencyOverrides = [
  {
    dependency = { groupId = "com.my-company" },
    cooldown = { minimumAge = "1 day" }
  },
  {
    dependency = { groupId = "com.example", artifactId = "foo" },
    cooldown = { minimumAge = "14 days" }
  }
]
```

The first matching entry wins, so list more specific patterns before broader ones. Note that even for
internal/company-controlled libraries it's worth keeping a small cooldown (e.g. one day) rather than zero:
those libraries can still pull in third-party transitive dependencies that were updated by hand and may
themselves be compromised. See the
[Scala Steward repo-specific configuration docs](https://github.com/scala-steward-org/scala-steward/blob/main/docs/repo-specific-configuration.md)
for more information.

### Versions Maven Plugin

The [Versions Maven Plugin](https://github.com/mojohaus/versions) updates dependency versions in a Maven project's
`pom.xml`. Since version 2.25.0, its `minimumReleaseAge` parameter (in days) skips releases younger than that in goals
such as `display-dependency-updates` and `use-latest-releases`. Use 2.25.3 or later: earlier releases could hold back
old versions on Windows.

```bash
mvn versions:use-latest-releases -Dversions.minimumReleaseAge=3
```

To apply it to every run in a project, set it as a property in `pom.xml` (`-Dversions.minimumReleaseAge=0` still
overrides it for a single run):

```xml
<properties>
  <versions.minimumReleaseAge>3</versions.minimumReleaseAge>
</properties>
```

To exempt trusted artifacts, list `groupId:artifactId` patterns in `minimumReleaseAgeExcludes` (`*` matches any
characters, and a bare `groupId` matches the whole group), for example
`-Dversions.minimumReleaseAgeExcludes='com.example:*,org.codehaus.mojo'`.

A release's age comes from the `Last-Modified` time of its POM in the repository. If no date can be found, the plugin
logs a warning and offers the version anyway. If the repository sends no `Last-Modified` header, the plugin uses the
download time instead, which can hold versions back longer. The cooldown only covers versions the plugin writes to
`pom.xml`, not transitive dependencies or version ranges that Maven resolves at build time. See the
[minimum release age example](https://www.mojohaus.org/versions/versions-maven-plugin/examples/minimum-release-age.html)
for more information.

## PHP Ecosystem

### Composer

[Composer](https://getcomposer.org/) added a cooldown policy in version
[2.11.0](https://getcomposer.org/changelog/2.11.0), implemented in
[pull request #12692](https://github.com/composer/composer/pull/12692). The `policy.cooldown.period` config key accepts
a duration string in the form `"<number> <unit>"` (with a unit of `second`, `minute`, `hour`, `day`, or `week`, e.g.
`"3 days"` or `"1 week"`) or an integer number of seconds. For project-level configuration in `composer.json`:

```json
{
    "config": {
        "policy": {
            "cooldown": {
                "period": "3 days"
            }
        }
    }
}
```

To set a global three-day cooldown (written to Composer's global `config.json`):

```bash
composer config -g policy.cooldown.period "3 days"
```

Or as an environment variable, which overrides the configured period:

```bash
export COMPOSER_POLICY_COOLDOWN_PERIOD="3 days"
```

The cooldown applies when Composer resolves dependencies (`composer update`, `require`, `remove`, and
`create-project`). Packages listed under `ignore` bypass the cooldown, and names support wildcards:

```json
{
    "config": {
        "policy": {
            "cooldown": {
                "period": "3 days",
                "ignore": {
                    "mycompany/*": "We trust the code in our own packages",
                    "symfony/security-bundle": "Security fixes need to be applied immediately"
                }
            }
        }
    }
}
```

To bypass the cooldown for a single run, pass `--no-cooldown` (e.g. `composer require --no-cooldown vendor/pkg`) or
set `COMPOSER_POLICY_COOLDOWN_PERIOD=0`.

The cooldown is measured from the `published-time` that Packagist.org reports for each version. A Composer repository
that does not provide `published-time` makes the command fail until you set `require-published-time` to `false` on that
repository, in which case Composer falls back to the author-supplied `time` field in each package's `composer.json`
(VCS, path, and artifact repositories always use that fallback). Versions with no date at all are let through rather
than blocked. See the [config documentation](https://getcomposer.org/doc/06-config.md#cooldown) for more information.

## .NET Ecosystem

### NuGet

[NuGet](https://www.nuget.org/) added a minimum publish age in NuGet 8.0, which ships with the .NET SDK 11.0.100 and
Visual Studio 18.12. It is set per package source with the `minPublishAgeHours` attribute in `nuget.config`, a whole
number of hours that defaults to `0`. To set a three-day cooldown for nuget.org:

```xml
<configuration>
  <packageSources>
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" minPublishAgeHours="72" />
  </packageSources>
</configuration>
```

Or from the command line, for the nuget.org source that the SDK adds to the user-level config (a value of `0` removes
the setting, and `dotnet nuget add source` accepts the same option for a new source):

```bash
dotnet nuget update source nuget.org --min-publish-age-hours 72
```

The cooldown limits which version NuGet picks on its own: `dotnet package add` without `--version`,
`dotnet package update`, and the Visual Studio package manager. Ordinary restore does not check package ages, so a
version pinned in a project file or lock file restores however new it is. Floating versions such as `4.*` fail restore
with [NU1020](https://learn.microsoft.com/en-us/nuget/reference/errors-and-warnings/nu1020) while a cooldown is enabled.

Redefining a source with the same key in a higher-priority `nuget.config` replaces all of its attributes, so a
redefinition without `minPublishAgeHours` turns the cooldown off for that source. When more than one source offers a
package, the least strict one wins, so set the attribute on every source.

To exempt packages on all sources, list them under `minPublishAgeExceptions`. A pattern is a case-insensitive package
ID or a prefix ending in `*`:

```xml
<configuration>
  <minPublishAgeExceptions>
    <package pattern="Contoso.*" />
  </minPublishAgeExceptions>
</configuration>
```

The nearest configuration file that defines `minPublishAgeExceptions` replaces the whole list from lower-priority files.

NuGet fails closed: a source with a minimum age that does not provide a publish date for a version reports an error
instead of treating the version as old enough. Local folder sources use each `.nupkg` file's modification time. See the
[minimum package publish age documentation](https://learn.microsoft.com/en-us/nuget/consume-packages/minimum-package-publish-age)
for more information.

## Tool Managers

### mise

[mise](https://mise.jdx.dev/) supports setting a minimum release age using a relative or absolute date.
Since v2026.6.2, a default of 24h is applied.

**Note:** mise contains many backends to install dependencies. Not all of them support minimum-release-age.
See [security documentation](https://mise.jdx.dev/security.html#minimum-release-age) for details.

To set a custom value, create a [mise.toml](https://mise.jdx.dev/configuration.html) with the following settings:

```toml
[settings]
minimum_release_age = "3d"
```

You can override the value for a particular package using:

```toml
[tools.trivy]
version = "latest"
minimum_release_age = "1d"
```

It is also possible to completely disable cooldown for a package or an entire backend using
[minimum_release_age_excludes](https://mise.jdx.dev/configuration/settings.html#minimum_release_age_excludes) or by
pinning a specific version.

```toml
[settings]
# Trivy and all the packages using the npm backend will have no cooldown at all
minimum_release_age_excludes = ["trivy", "npm:*"]

[tools]
node = "22.5.0" # This version will be installed regardless of the minimum_release_age setting
```

You can list packages using a particular backend by default using `mise registry | grep '  npm:'`.
Packages can also have fallback backends. This is relevant if you disable a backend. To list all packages using a
backend as fallback, use `mise registry | grep -v '  npm:' | grep ' npm:'`.

## IDE Extensions

### VS Code

VS Code can delay automatic extension updates with the `extensions.autoUpdateDelay` setting, introduced in version
1.125. Version 1.123 first shipped a fixed two-hour delay; 1.125 made it configurable. The value is the delay in
hours: VS Code will not auto-update an installed extension until that many hours have
passed since the new version was published to the Marketplace. The default is `12` hours (it was `2` hours before
version 1.134), and setting it to `0` updates extensions as soon as new versions are available. For a three-day
cooldown, set it to `72` in your `settings.json`:

```json
"extensions.autoUpdateDelay": 72
```

This only takes effect when extension auto-update is enabled, and it only gates updates to already-installed
extensions, not the first install of a new extension. A broader feature request
([#316867](https://github.com/microsoft/vscode/issues/316867)) asked for a `minimumReleaseAge` setting that would also
delay installing newly published extensions and versions; it was closed for the 1.125 milestone, but only the
auto-update delay above shipped, so first installs are still not gated. Until that changes, review changelogs before
installing a brand-new extension, and pin extension versions where possible.

### Cursor

Unlike VS Code, [Cursor](https://cursor.com/docs/configuration/extensions) can delay both installs and updates of
extensions until a marketplace version has been published for a minimum number of hours. Individual users can set
it in their `settings.json`; for a three-day cooldown:

```json
"extensions.installCooldownHours": 72
```

Team owners and admins can enforce a cooldown for the whole team under Team settings → Security & automation →
Marketplace Install Cooldown (hours). The default is `0`, which disables the cooldown. When a team sets a value above
`0`, it overrides each user's `extensions.installCooldownHours`, so developers cannot opt back into instant updates.

## GitHub Actions

GitHub Actions has no native cooldown feature, though actions referenced in workflows are dependencies like any other:
in the March 2025
[tj-actions/changed-files compromise](https://www.stepsecurity.io/blog/harden-runner-detection-tj-actions-changed-files-action-is-compromised),
attackers re-pointed existing version tags at a malicious commit that leaked CI secrets from over 20,000 repositories.
Pin actions to full commit SHAs so that a moved tag cannot change what your workflow runs, and apply a cooldown when
updating those pins.

### actions-up

[actions-up](https://github.com/azat-io/actions-up) is an interactive CLI that scans workflows and composite actions
and updates the actions they reference, pinning them to full commit SHAs by default. It added cooldown support via the
`--min-age` flag in version 1.6.0, and since version 1.16.0 a one-day cooldown is enabled by default. The value is a
number of days:

```bash
npx actions-up --min-age 3
```

Since version 1.21.0, the `--min-age-exclude` flag skips the cooldown for actions matching a regex pattern, using the
same syntax as `--exclude`. This is useful for trusted actions such as your own reusable workflows, or for pulling an
urgent fix. Anchor the pattern so that look-alike owners do not match:

```bash
npx actions-up --min-age-exclude "^my-org/"
```

On older versions, run with `--min-age 0` and select only the action you need. Dependabot and Renovate can also
update GitHub Actions with the cooldown settings shown in [Dependency update bots](#dependency-update-bots). See the
[actions-up documentation](https://github.com/azat-io/actions-up#readme) for more information.

## Other ecosystems

These language ecosystems currently offer no native cooldown support. There's
a [proposal](https://github.com/golang/go/issues/76485) for Go, but the proposal review group
placed it on hold in June 2026. [Julia's Pkg](https://github.com/JuliaLang/Pkg.jl/issues/4670) and
[Dart's pub](https://github.com/dart-lang/pub/issues/4791) also have open feature requests.
Swift Package Manager doesn't have
native cooldowns either, and no open request exists requesting this feature as of today. Your best bet is
locking your dependencies to exact versions, and configuring cooldowns in Dependabot or Renovate for automated updates
(see below).

Maven/Gradle (Java) don't have native cooldowns either. For Maven, the [Versions Maven Plugin](#versions-maven-plugin)
can skip recent releases when it updates `pom.xml`, and the third-party [Scala Steward](#scala-jvm-ecosystem) bot
described above can apply cooldowns to Maven projects (though it's not heavily used outside of Scala; note that Scala
Steward does not officially support Gradle).

For all of these, the [security scanners](#security-scanners-and-pr-checks) and
[registry-level proxies](#registry-level-proxies) described below can enforce a cooldown externally.

Homebrew applies a one-day cooldown to npm, pip, and Bundler packages inside its own formula builds
([#21919](https://github.com/Homebrew/brew/pull/21919), merged April 2026; Bundler added in
[#22555](https://github.com/Homebrew/brew/pull/22555)), but a user-facing setting was
[declined](https://github.com/Homebrew/brew/issues/22659). The maintainers argue that human review of every formula
update already provides the delay that language-ecosystem cooldowns try to recreate, and that a blanket cooldown would
slow down critical fixes for everyone. See
[Homebrew's supply chain security page](https://docs.brew.sh/Homebrew-Security-and-Supply-Chain) for the reasoning.

One related note: the community-run [gem.coop package index](https://gem.coop), an alternative to RubyGems, is
beta-testing a 48-hour delay on newly published gems at the registry level.

## Dependency update bots

If you rely on automated dependency updates, you can configure cooldowns in their configurations as well. Renovate has
supported dependency cooldowns the longest; its `minimumReleaseAge` (formerly `stabilityDays`) has been supported for
years. Renovate 42 even made a 3-day minimum the default for npm via the `config:best-practices` preset.

To configure a cooldown of three days in your `renovate.json` file, use:

```json
{
  "packageRules": [
    {
      "matchUpdateTypes": [
        "major",
        "minor",
        "patch"
      ],
      "minimumReleaseAge": "3 days"
    }
  ]
}
```

Renovate can only age a release that has a timestamp. Since Renovate 42,
[`minimumReleaseAgeBehaviour`](https://docs.renovatebot.com/configuration-options/#minimumreleaseagebehaviour) defaults
to `timestamp-required`: a release without a timestamp is treated as not yet old enough, and its update is held back
indefinitely. This matters behind artifact proxies that strip release timestamps and for registries that never return
them (container images on GHCR, Quay, or ECR, for example). Set `"minimumReleaseAgeBehaviour": "timestamp-optional"`
to raise such updates without an age check; Renovate then logs a warning for each one. Renovate 41 defaults to the
fail-open behaviour, with `timestamp-required` available as an opt-in since 41.150.0.

Dependabot also has a cooldown feature.
[Since July 2026](https://github.blog/security/supply-chain-security/disrupting-supply-chain-attacks-on-npm-and-github-actions/)
it applies a default three-day cooldown to version updates even without any configuration (security updates remain
exempt). You can customize it in `dependabot.yml`:

```yaml
version: 2
updates:
  - package-ecosystem: pip
    directory: /
    schedule:
      interval: daily
    cooldown:
      default-days: 3
      semver-major-days: 7
      semver-minor-days: 3
      semver-patch-days: 3
      exclude:
        - internal-*
```

The optional `include` and `exclude` lists (up to 150 entries each, `*` wildcards supported) restrict which
dependencies the cooldown applies to. `exclude` always wins over `include`, so a dependency listed in both is updated
immediately. See the
[Dependabot options reference](https://docs.github.com/en/code-security/dependabot/working-with-dependabot/dependabot-options-reference#cooldown-)
for details.

Both Renovate and Dependabot exempt security updates from cooldowns, so critical CVE fixes still get PRs immediately.
With Renovate, your package manager's own cooldown still applies when the PR updates the lockfile, and can block a fix
that is younger than that cooldown. For pnpm, npm, and Cargo, you can let security fixes through by setting
[`toolSettings.minimumReleaseAgeExcludeSecurityUpdates`](https://docs.renovatebot.com/configuration-options/#toolsettingsminimumreleaseageexcludesecurityupdates)
to `true` in your Renovate config (it is off by default). Before Renovate 45.38.0, this option was named
`toolSettings.pnpmMinimumReleaseAgeExcludeSecurityUpdates` and only covered pnpm. What it does depends on the tool:

- **pnpm**: adds the fixed version to `minimumReleaseAgeExclude` if `pnpm-workspace.yaml` sets `minimumReleaseAge`.
  Without that setting, pnpm's built-in one-day cooldown isn't strict, so it doesn't block the fix.
- **npm** (11.17+): exempts the package during the lockfile update if the project's `.npmrc` sets `min-release-age`. The
  exemption covers every version, so if `package.json` uses a range, npm installs the newest version in that range.
- **Cargo**: turns off the age check for the whole `cargo update` command, so new dependencies that the fix pulls in
  are not checked either.

For other tools, such as Yarn, add a temporary exemption yourself (see [Bypassing cooldowns](#bypassing-cooldowns)).

## Security scanners and PR checks

Some security products enforce a cooldown at review time rather than at install time. That makes them a second line
of defense in CI, and the only option for ecosystems without a native setting.

- [Socket](https://docs.socket.dev/docs/cool-down-policy) raises a `recentlyPublished` alert for any package version
  whose publish date falls inside a configurable window. The "Recently Published Alert Threshold" (0 to 365 days,
  default 0, meaning off) is set once under Settings → Alerts → Scans and applies org-wide to every ecosystem Socket
  scans: npm, PyPI, Maven, Cargo, RubyGems, NuGet, Go, Conda, and OpenVSX.
- [StepSecurity](https://docs.stepsecurity.io/github/github-checks/configuration) offers a "Package Cooldown" GitHub
  check that fails a pull request introducing or updating a dependency published within the last N days (default 2).
  It covers npm, PyPI, Maven, and NuGet, and the window is configured per organization or repository.

## Registry-level proxies

Organizations that run a caching proxy such as JFrog Artifactory or Sonatype Nexus in front of public registries can
enforce cooldowns at the registry level, overriding any project or CI-specific configuration. These proxies can hold
newly published versions in quarantine for a configurable period before making them available for download. This works
across ecosystems (npm, PyPI, Maven, and others) and ensures that even tools without native cooldown support benefit
from a delay.

[Cloudsmith](https://docs.cloudsmith.com/supply-chain-security/epm/cooldown-policy) takes a different approach from
quarantine: its cooldown policy filters at the index level, hiding versions younger than `within_past_days` from the
package index entirely, so package managers resolve to an older version instead of failing a download. Policies are
written in Rego, scoped with `included_repositories` and `excluded_repositories`, and cover Cargo, Conda, Docker, Go,
Maven, npm, NuGet, and Python.

[Depot Packages](https://depot.dev/docs/packages/repositories#control-which-dependencies-are-available) has a minimum
release age setting on its caching and virtual repositories. Upstream versions younger than that age are left out of
most package indexes, and direct downloads of them are rejected. "Exempt" rules let specific packages or versions
through early, and your own private uploads are never delayed. It only works for formats with reliable publish times,
so it does not apply to APT.

AWS CodeArtifact has no cooldown setting, but AWS
[documents a CI pattern](https://docs.aws.amazon.com/codeartifact/latest/ug/package-version-age-gating.html) for
gating on version age. CodeArtifact preserves the upstream publish timestamp when it caches a package (the npm
packument `time` field, the Maven `Last-Modified` header, NuGet's `catalogEntry.published`, the crates.io V1 API
`created_at`, and PyPI's `upload-time`), so a pipeline step can read it and fail the build for anything younger than
the cutoff. Because the npm and PyPI timestamps come through in their standard formats, pnpm, Yarn, Renovate, and uv
apply their own cooldowns through CodeArtifact without changes. Do not gate on the `publishedTime` field returned by
`describe-package-version`: it reflects ingestion time and silently falls back to the record's last-updated time.

For self-hosted npm setups, the open-source [Verdaccio](https://verdaccio.org/) registry proxy provides the same via
its bundled `@verdaccio/package-filter` plugin: set `minAgeDays` to hide any version published less than N days ago
(the plugin is enabled by default but filters nothing until rules like `minAgeDays` are configured).

## Container images

The configurations above work fine in your developer setups, but if you're building container images for development,
those settings don't carry over automatically. If your team maintains shared base images for development, bake the
cooldown configs into those images so that individual developers don't have to remember to configure these settings
themselves.

### Relative durations

uv, pip (26.1+), npm, pnpm, Bun, Deno, and Yarn all accept relative durations, so you can just set environment
variables or add config files into the image at build time. These don't go stale because the duration is always
relative to "now".

In a `Containerfile`:

```dockerfile
FROM quay.io/fedora/fedora

# pip cooldown (26.1+)
ENV PIP_UPLOADED_PRIOR_TO="P3D"

# uv cooldown
ENV UV_EXCLUDE_NEWER="3 days"

# npm cooldown (if you also use Node)
COPY .npmrc /path/to/your/app/dir
```

Every `pip install`, `uv sync`/`uv pip install`, or `npm install` inside the container respects the cooldown with no
extra work.

### Absolute timestamps

For older pip versions (pip < 26.1)), compute the absolute cutoff date at build time in the same `RUN` step
that installs your dependencies:

```dockerfile
FROM quay.io/fedora/fedora

COPY requirements.txt .
RUN PIP_UPLOADED_PRIOR_TO=$(date -u -d '3 days ago' '+%Y-%m-%dT%H:%M:%SZ') \
    pip install -r requirements.txt
```

The date is evaluated when the image is built, which is exactly when `pip install` runs. If you maintain development
containers where developers might run `pip install` interactively, you'll also want the cooldown to apply at runtime.
You can replicate the same shell function wrapper from the earlier section into `/etc/profile.d/` so it's sourced
for all interactive shells:

```dockerfile
COPY pip-cooldown.sh /etc/profile.d/pip-cooldown.sh
```

## cooldowns.sh

The [`cooldowns.sh`](https://github.com/mprpic/cooldowns/blob/main/cooldowns.sh) script is a small helper that
configures cooldowns across multiple package managers in a single command and can verify that everything is set up
correctly. It supports pip, uv, poetry, pdm, npm, pnpm, Yarn, Bun, Deno, Cargo, Bundler, and NuGet.

### Setting cooldowns

```bash
cooldowns.sh set pip 3d
cooldowns.sh set uv "3 days"
cooldowns.sh set npm 7d
```

Each `set` command writes a user-wide configuration for that tool. Project-level configs are not modified. The exact
location depends on the tool:

| Tool    | Method                                              | Location                                       |
|---------|-----------------------------------------------------|------------------------------------------------|
| pip     | Env var export (26.1+) or shell wrapper (older)     | `/etc/profile.d/cooldowns.sh` (or `~/.bashrc`) |
| uv      | Env var export                                      | `/etc/profile.d/cooldowns.sh` (or `~/.bashrc`) |
| poetry  | `poetry config` setting                             | `~/.config/pypoetry/config.toml`               |
| pdm     | `pdm config` setting (requires PDM >= 2.27.0)       | `~/.config/pdm/config.toml`                    |
| npm     | `.npmrc` key                                        | `~/.npmrc`                                     |
| pnpm    | `pnpm config set --location=global` setting         | `~/.config/pnpm/config.yaml` (v10: `rc`)       |
| yarn    | Env var export                                      | `/etc/profile.d/cooldowns.sh` (or `~/.bashrc`) |
| bun     | `bunfig.toml` key                                   | `~/.bunfig.toml` (or `$XDG_CONFIG_HOME/`)      |
| deno    | Shell aliases                                       | `/etc/profile.d/cooldowns.sh` (or `~/.bashrc`) |
| cargo   | Env var export (Cargo >= 1.100 or `cargo-cooldown`) | `/etc/profile.d/cooldowns.sh` (or `~/.bashrc`) |
| bundler | Env var export (requires Bundler >= 4.0.13)         | `/etc/profile.d/cooldowns.sh` (or `~/.bashrc`) |
| nuget   | `nuget.org` source attribute (.NET SDK >= 11.0.100) | `~/.nuget/NuGet/NuGet.Config`                  |

Tools that use profile scripts write to `/etc/profile.d/cooldowns.sh` if the directory exists and is writable,
otherwise they fall back to `~/.bashrc`. On macOS, the config directories are
`~/Library/Application Support/pypoetry/` for poetry, `~/Library/Application Support/pdm/` for PDM, and
`~/Library/Preferences/pnpm/` for pnpm.

Tools that only support project-level configuration are not covered by this script. This includes pipenv
(`cool-down-period` in the Pipfile), pixi (`exclude-newer` in `pixi.toml`), and Scala Steward
(`updates.cooldown.minimumAge` in `.scala-steward.conf`). The script doesn't cover mise either, but you can set
`minimum_release_age` user-wide yourself, under `[settings]` in `~/.config/mise/config.toml`.

For pipenv specifically, the `PIP_UPLOADED_PRIOR_TO` environment variable set by `cooldowns.sh set pip` is inherited by
pipenv since it uses pip under the hood.

### Checking cooldowns

```bash
cooldowns.sh check
```

The `check` command scans all installed package managers and reports their cooldown status:

```text
Checking dependency cooldown configurations...

  ok      pip      PIP_UPLOADED_PRIOR_TO='P3D' (3-day cooldown) in /etc/profile.d/cooldowns.sh
  ok      uv       UV_EXCLUDE_NEWER="3 days" in /etc/profile.d/cooldowns.sh
  ok      npm      min-release-age=3d in /home/user/.npmrc
  MISS    cargo    no cooldown configured

3 configured, 0 warnings, 1 not configured
```

It exits non-zero if any tool is missing a cooldown or has a stale configuration, making it useful as a CI gate.

### Usage in containers

The script can also be used in `Containerfile`/`Dockerfile` builds. Copy it into the image and run `set` commands
during the build:

```dockerfile
FROM quay.io/fedora/fedora

COPY cooldowns.sh /usr/local/bin/
RUN cooldowns.sh set pip 3d && cooldowns.sh set uv 3d && cooldowns.sh set npm 3d
```

You can also add a `check` step to verify everything is configured:

```dockerfile
RUN cooldowns.sh check
```

## Quick reference

| Package Manager | Cooldown support                           | Configuration                                                     |
| --------------- | ------------------------------------------ | ----------------------------------------------------------------- |
| pip             | Relative durations (26.1+)                 | `PIP_UPLOADED_PRIOR_TO="P3D"` / `--uploaded-prior-to P3D`         |
| uv              | Relative durations                         | `exclude-newer = "3 days"` in `uv.toml` / `pyproject.toml`        |
| pipenv          | Relative durations (2026.6.2+)             | `cool-down-period = "3d"` in `Pipfile`                            |
| pipx            | Relative durations (1.16.0+)               | `PIPX_COOLDOWN=3` / `--cooldown 3`                                |
| poetry          | Relative durations                         | `solver.min-release-age=3` in `poetry.toml`                       |
| PDM             | Relative durations (2.26.9+)               | `exclude-newer = "3d"` in `pyproject.toml`                        |
| pixi            | Relative durations (0.67.0+)               | `exclude-newer = "3d"` in `pixi.toml`                             |
| conda           | Relative durations (26.9.0+, classic solver) | `exclude_newer: 3d` in `.condarc`                               |
| micromamba      | Relative durations (2.10.0+)               | `exclude_newer: 3d` in `.mambarc`                                 |
| npm             | Relative durations; exclusions (11.17+)    | `min-release-age=3` in `.npmrc`                                   |
| pnpm            | Relative durations (1-day default in v11+) | `minimumReleaseAge: 4320` in `pnpm-workspace.yaml`                |
| Yarn            | Relative durations (1-day default, 4.15+)  | `npmMinimalAgeGate: "3d"` in `.yarnrc.yml`                        |
| Bun             | Relative durations                         | `minimumReleaseAge = 259200` in `bunfig.toml`                     |
| Deno            | Relative durations (24h default in 2.9+)   | `minimumDependencyAge: "P3D"` in `deno.json`                      |
| npm-check-updates | Relative durations (18.2.0+)             | `ncu --cooldown 3`; reads npm/pnpm/Yarn cooldown config (20.0.0+) |
| Cargo           | Relative durations (1.100+)                | `global-min-publish-age = "3 days"` in `~/.cargo/config.toml`     |
| Bundler         | Relative durations (4.0.13+)               | `bundle config set cooldown 3` / `--cooldown 3`                   |
| Hex             | Relative durations (2.5.0+)                | `mix hex.config cooldown 3d` / `HEX_COOLDOWN="3d"`                |
| Scala Steward   | Relative durations (0.38.0+)               | `updates.cooldown.minimumAge = "3 days"` in `.scala-steward.conf` |
| Versions Maven Plugin | Relative durations (2.25.0+)         | `-Dversions.minimumReleaseAge=3` / property in `pom.xml`          |
| Composer        | Relative durations (2.11.0+)               | `policy.cooldown.period = "3 days"` in `composer.json`            |
| NuGet           | Relative durations (8.0+)                  | `minPublishAgeHours="72"` per source in `nuget.config`            |
| GitHub Actions  | Third-party only (1-day default)           | `npx actions-up --min-age 3` via `actions-up`                     |
| Mise            | Relative durations                         | `settings.minimum_release_age = "3d"` in `mise.toml`              |
| VS Code         | Update delay only (1.125+)                 | `"extensions.autoUpdateDelay": 72` in `settings.json`             |
| Cursor          | Install and update delay                   | `"extensions.installCooldownHours": 72` in `settings.json`        |
| Go              | Not available                              | Dependabot/Renovate only                                          |
| Maven/Gradle    | Not available                              | Dependabot/Renovate; Versions Maven Plugin (Maven only)           |

## Bypassing cooldowns

When a vulnerability is disclosed and a fix is already available, you may need to pull a specific package immediately
without waiting for the cooldown to expire. Most package managers provide a way to exempt individual packages or
disable the cooldown for a single run. The table below summarizes the bypass mechanism for each tool:

| Package Manager | Per-package bypass | How to bypass                                                                                       |
| --------------- | ------------------ | --------------------------------------------------------------------------------------------------- |
| pip             | No                 | Unset env var or override on CLI; see [pip section](#pip)                                           |
| uv              | Yes                | `exclude-newer-package = { pkg = false }` in config or `--exclude-newer-package pkg=false`          |
| pipenv          | No                 | Remove `cool-down-period` from `Pipfile` or install directly with pip                               |
| pipx            | Per-run only       | `--cooldown 0` disables for a single command                                                        |
| poetry          | Yes                | `solver.min-release-age-exclude = "pkg"` or env var                                                 |
| PDM             | Yes (2.29.1+)      | `[tool.pdm.resolution.exclude-newer-override]` table, set to `false`                                |
| pixi            | Yes (0.84.0+)      | `exemptions` under `[workspace.exclude-newer]` / `pypi-exclude-newer`, e.g. `pkg = "*"`             |
| conda           | Yes                | `exclude_newer_package` map in `.condarc`, set to `false`                                           |
| micromamba      | Yes                | `exclude_newer_package` map set to `false`, or `--exclude-newer-package '{pkg: false}'`             |
| npm             | Yes (11.17+)       | `min-release-age-exclude[]` in `.npmrc` (globs supported)                                           |
| pnpm            | Yes                | `minimumReleaseAgeExclude` list (supports globs and version pins)                                   |
| Yarn            | Yes                | `npmPreapprovedPackages` list (supports globs)                                                      |
| Bun             | Yes                | `minimumReleaseAgeExcludes` list in `bunfig.toml`                                                   |
| Deno            | Yes                | Object form with `exclude` array in `deno.json`                                                     |
| npm-check-updates | Yes              | `cooldown` predicate function in `.ncurc.js` (19.1.0+)                                              |
| Cargo           | Per-run only       | `CARGO_RESOLVER_INCOMPATIBLE_PUBLISH_AGE=allow cargo update -p <crate> --precise <ver>`             |
| Bundler         | Per-run only       | `--cooldown 0` disables for entire run; per-source in `Gemfile`                                     |
| Hex             | Per-repo only      | `cooldown_exclude_repos` exempts entire repositories; `HEX_COOLDOWN=0` disables for run             |
| Scala Steward   | Yes                | `dependencyOverrides` with per-dependency `cooldown.minimumAge`                                     |
| Versions Maven Plugin | Yes          | `minimumReleaseAgeExcludes` patterns; `-Dversions.minimumReleaseAge=0` disables for run             |
| Composer        | Yes                | `policy.cooldown.ignore` list (supports wildcards); `--no-cooldown` disables for run                |
| NuGet           | Yes                | `minPublishAgeExceptions` patterns (ID or `Prefix.*`); `--version` on `dotnet package add`          |
| actions-up      | Yes (1.21.0+)      | `--min-age-exclude` regex pattern (e.g. `"^my-org/"`); `--min-age 0` disables for run               |
| mise            | Yes                | Per-tool `minimum_release_age` or `minimum_release_age_excludes`; pinned versions auto-bypass       |

**Important:** always revert bypass exemptions after installing the fix. A forgotten entry in a config file
permanently weakens your cooldown protection for that package. For tools with per-package support, add the
exemption, install the fix, then remove it. For tools without per-package support (pip, npm < 11.17), temporarily override
the cooldown for the entire install command and pin the version you need.
Both [Renovate](https://docs.renovatebot.com/) and [Dependabot](https://docs.github.com/en/code-security/dependabot)
exempt security updates from their own cooldowns by default, so CVE fix PRs still arrive immediately. With Renovate,
your package manager's own cooldown can still block the PR's lockfile update (see
[Dependency update bots](#dependency-update-bots)).

## FAQ

### How long should my cooldown be?

A longer cooldown catches more compromised releases, while a shorter one gets you fixes and features sooner. The
(minimal) [analysis above](#does-it-actually-work) found that most supply-chain attacks are caught within a week,
and a three-day cooldown would have blocked the majority of recent (2025/2026) incidents. As a rough guide:

- **Aggressive (12–24 hours):** covers the fast-exploitation window; many attacks are caught within hours.
- **Balanced (3 days):** the default several tools now ship (Dependabot, and Renovate's npm best-practices preset).
- **Conservative (7 days):** catches nearly all historical incidents, at the cost of slower updates.

Several package managers now enable a cooldown by default: pnpm (1 day since v11), Deno (24 hours since 2.9), and
Yarn (1 day since 4.15). Pick a number you're comfortable with and apply it consistently; even one day makes a real
difference.

### Would cooldowns still work if everyone adopted them? Am I offloading my risks onto others?

Security vendors and researchers continuously scan newly published packages using automated static and dynamic
analysis tools. They are not using cooldowns themselves; their entire purpose is to catch malicious releases as
early as possible. When they flag a package, the registry pulls it, typically within hours. So even in a world
where every developer uses cooldowns, malicious packages would still be detected and removed well before the
cooldown window expires. This also means that adopting cooldowns does not merely offload _your_ risks onto others,
but relies on the work of security vendors and researchers to catch malicious packages first.

### Don't cooldowns block security fixes?

Cooldowns are one part of a secure supply chain, not the whole thing. The other part is active vulnerability
scanning and dependency update bots. Both [Dependabot](https://docs.github.com/en/code-security/dependabot) and
[Renovate](https://docs.renovatebot.com/) exempt security updates from their own cooldowns automatically, so PRs for
critical CVE fixes still arrive immediately.

Native package-manager cooldowns can't tell a security fix from any other new release, they only filter by age.
A CVE fix published inside the cooldown window is held back too. You can override behavior manually: exempt the
package where your tool supports it (uv, poetry, npm, pnpm, Yarn, Bun, Deno, and others), or override the
whole install where it doesn't (notably pip). See [Bypassing cooldowns](#bypassing-cooldowns) for per-tool syntax.

### Should cooldowns replace lockfiles?

No. If your dependencies are locked (via `package-lock.json`, `uv.lock`, `poetry.lock`, etc.) and you only update
the lockfile deliberately, you're already protected most of the time. You won't pull in a newly published malicious
version unless you explicitly run an update. Cooldowns and lockfiles solve different problems. Lockfiles ensure
reproducible installs; cooldowns protect the moment when you _do_ resolve new versions. If you use automated
dependency update bots like Renovate or Dependabot to keep your lockfile current, configure cooldowns in those tools
so that new versions still go through a waiting period before a PR is opened.

## Conclusion

It is worth noting that cooldowns don't protect against typosquatting, long-term maintainer compromise, or zero-day
vulnerabilities in packages you already have installed. Attacks like the xz-utils compromise, where a trusted maintainer
introduced a backdoor over the course of months, are fundamentally different from the compromises that cooldowns target.
Those attacks are also rare and require a much higher level of sophistication; they are better addressed by code review,
reproducible builds, and distribution-level auditing.

A cooldown can also delay legitimate security patches, so pair cooldowns with active vulnerability alerting
(`pip-audit`, `npm audit`, Dependabot security updates) to make sure critical fixes still reach you quickly. And
cooldowns only work if the malicious release is caught during the waiting period: a patient attacker can try to
outlast one by delaying the payload so it activates only after the cooldown expires, though that only gives
scanners and researchers more time to catch them first.

That said, most real-world package compromises follow the same pattern: an attacker publishes a malicious version, and
it gets caught and pulled within hours or days. A three-day cooldown would have blocked the majority of recent incidents
with zero ongoing effort after initial setup. Pick a number, configure it, and stay safe out there!

## Changelog

<details markdown>
<summary>Show all entries</summary>

- **2026-12-23**: Added Depot Packages to the registry-level proxy cooldown options.
- **2026-12-08**: Added Versions Maven Plugin (Maven) cooldown documentation.
- **2026-11-16**: Added NuGet (.NET) cooldown documentation.
- **2026-11-12**: Documented Cargo's native `global-min-publish-age` setting (Rust 1.100).
- **2026-11-04**: Added Composer (PHP) cooldown documentation.
- **2026-11-04**: Documented micromamba's `exclude_newer` setting (mamba 2.10.0).
- **2026-10-05**: Added Cursor extension cooldown documentation.
- **2026-10-05**: Documented conda's `exclude_newer` setting (conda 26.9.0).
- **2026-09-22**: Documented the `gem` command's `--cooldown` option (RubyGems 4.1.0).
- **2026-09-22**: Documented uv's per-index `exclude-newer` setting for private registries.
- **2026-09-22**: Added pipx cooldown documentation.
- **2026-09-14**: Added AWS CodeArtifact's age-gating pattern and a note on Homebrew's internal cooldown.
- **2026-09-14**: Added Socket and StepSecurity PR-time cooldown checks and Cloudsmith's index-level cooldown policy.
- **2026-09-14**: Added npm-check-updates `--cooldown` documentation.
- **2026-09-14**: Documented Dependabot's cooldown `include`/`exclude` lists.
- **2026-08-03**: Noted Dart/pub's open cooldown proposal.
- **2026-08-03**: Added Verdaccio to the registry-level proxy cooldown options.
- **2026-08-03**: Added PDM cooldown documentation.
- **2026-08-03**: Noted Yarn's default one-day cooldown (enabled since 4.15.0).
- **2026-08-03**: Noted Deno's default 24-hour cooldown (enabled since 2.9).
- **2026-08-03**: Dependabot defaults to a three-day cooldown for version updates.
- **2026-08-03**: Hex (Elixir) cooldown feature shipped in v2.5.0.
- **2026-07-22**: Added npm 12 `min-release-age-exclude` per-package bypass documentation.
- **2026-07-22**: Added pipenv cooldown documentation.
- **2026-07-21**: Added GitHub Actions cooldown documentation (`actions-up`).
- **2026-06-26**: Added Mise documentation.
- **2026-06-19**: Updated VS Code documentation for the `extensions.autoUpdateDelay` setting.
- **2026-06-18**: Added per-package bypass documentation.
- **2026-06-12**: Added Hex (Elixir) cooldown documentation.
- **2026-06-03**: Added Bundler (RubyGems) cooldown documentation.
- **2026-06-01**: Added VS Code documentation.
- **2026-05-27**: Added Scala Steward cooldown documentation.
- **2026-05-26**: Added pixi documentation.
- **2026-05-21**: Added poetry configuration documentation and a note on private PyPI registries.
- **2026-05-08**: Documented pip 26.1+ duration format support.

</details>
