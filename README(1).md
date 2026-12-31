<div align="center">

# 🌍 install_mpas.sh

### A one-script, end-to-end MPAS-Atmosphere toolkit

**install_mpas.sh** builds **MPAS-Model** and its entire dependency stack
(MPICH · netCDF · PnetCDF · PIO 2 · METIS · WPS ungrib) from source —
**no root needed** — then drives the complete workflow with single commands:

> 🗺️ create limited-area domains → 📥 fetch & prepare IC/BC data → 🏃 run forecasts → 📊 post-process
> ➕ *optional MPAS-JEDI data assimilation*

[🚀 Quick Start](#quick-start) · [🗺️ The Five Phases](#five-phases) · [🌍 Limited-Area Guide](#limited-area-walkthrough) · [🧰 CLI Reference](#cli-reference) · [🛠️ Troubleshooting](#troubleshooting) · [❓ FAQ](#faq)

<br/>

![version](https://img.shields.io/badge/version-3.1.6-1f6feb?style=flat-square)
![MPAS-Model](https://img.shields.io/badge/MPAS--Model-8.4.2-teal?style=flat-square)
![MPAS-JEDI](https://img.shields.io/badge/MPAS--JEDI-optional-f59e0b?style=flat-square)
![platform](https://img.shields.io/badge/platform-Linux%20%20x86__64-lightgrey?style=flat-square)
![root](https://img.shields.io/badge/privileges-no%20root%20needed-2ea043?style=flat-square)
![bash](https://img.shields.io/badge/written%20in-pure%20bash-1f425f?logo=gnubash&logoColor=white&style=flat-square)

<!-- Add your own badge when you pick a license, e.g.:              -->
<!-- ![License](https://img.shields.io/badge/license-MIT-blue)       -->

</div>

---

## ✨ Highlights

| | |
|---|---|
| 🧱 **One prefix, everything built** | MPICH, zlib, HDF5, netCDF-C/F, PnetCDF, PIO 2, METIS, WPS ungrib, convert_mpas and MPAS-Model — all compiled with the same gcc/gfortran toolchain, exactly as the [User's Guide](https://mpas-dev.github.io/) prescribes. |
| 🔑 **No root, no sudo** | Everything lands in one user-owned prefix (`$HOME/mpas` by default). |
| 🧭 **Five-phase CLI** | `install → domain → data → run → post` — each phase is one command via the `./mpas` shortcut. |
| 🌐 **Limited-area native** | Regional meshes from the NCAR mesh library + MPAS-Limited-Area; IC & LBC preparation, terrain blending, boundary application — the full Guide §8.2 workflow. |
| ⏯️ **Resumable & updatable** | Stamped stages (`--continue`), release management (`--install/--update/--list`), tarball cache, mirrors, proxy support. |
| 🔬 **Optional MPAS-JEDI** | The JCSDA mpas-bundle data-assimilation stack, with the installer handling the known build quirks (Qhull targets, esmf.mk Fortran runtime, …). |

---

<a id="quick-start"></a>

## 🚀 Quick Start

```bash
# 1 · build the whole stack (30–120 min)
./install_mpas.sh

# 2 · create a case with a global mesh from the NCAR mesh library
cd ~/mpas/run
./mpas --mkdomain conus --mesh x1.40962

# 3 · fetch GFS initial/boundary data and decode with ungrib
./mpas --getdata gfs --date 20261229 --cycle 00 --end 24 --step 6 --domain conus

# 4 · run the forecast (init_atmosphere + atmosphere under MPI)
./mpas --run conus --tasks 4

# 5 · quick-look + convert to a lat/lon grid
./mpas --post conus
```

<details>
<summary><b>🌱 Absolutely minimal first run</b> (2 commands — click to expand)</summary>

```bash
./install_mpas.sh            # build everything
cd ~/mpas/run && ./mpas --mkdomain demo --mesh x1.40962 && ./mpas --run demo
```

A global 120-km mesh run needs nothing else — no data download, no LBCs.
</details>

---

<a id="five-phases"></a>

## 🗺️ The Five Phases

```mermaid
flowchart LR
    A["1️⃣ INSTALL<br/>build the stack<br/><i>./install_mpas.sh</i>"] --> B["2️⃣ DOMAIN<br/>create a case<br/><i>--mkdomain</i>"]
    B --> C["3️⃣ DATA<br/>GFS IC / BC<br/><i>--getdata gfs</i>"]
    C --> D["4️⃣ RUN<br/>IC → LBC → forecast<br/><i>--run</i>"]
    D --> E["5️⃣ POST<br/>inspect & convert<br/><i>--post</i>"]
    style A fill:#e8f0f8,stroke:#1f6feb
    style B fill:#e8f0f8,stroke:#1f6feb
    style C fill:#e8f0f8,stroke:#1f6feb
    style D fill:#e8f0f8,stroke:#1f6feb
    style E fill:#e8f0f8,stroke:#1f6feb
```

| Phase | Command | What happens |
|:---|:---|:---|
| 📦 **Install** | `./install_mpas.sh` | Downloads and builds the full stack; prepares `~/mpas/run` with executables, physics tables, namelist & streams templates. |
| 🗺️ **Domain** | `./mpas --mkdomain NAME --mesh x1.N` | Creates a case directory; fetches mesh + static file from the NCAR mesh library (cached in `~/mpas/static`). |
| 📥 **Data** | `./mpas --getdata gfs --date D --cycle H --end E --step S` | Downloads 0.25° GFS GRIB2 from NOAA NOMADS, links `GRIBFILE.AAA…`, writes `namelist.wps`, runs ungrib → `FILE:YYYY-MM-DD_HH` intermediates. |
| 🏃 **Run** | `./mpas --run NAME --tasks N` | Runs `init_atmosphere_model`, generates the MPI decomposition with gpmetis (`-minconn -contig -niter=200`), then `atmosphere_model` under `mpirun -n N`. |
| 📊 **Post** | `./mpas --post NAME` | Lists output files, dumps a header with `ncdump`, converts to a lat/lon grid with `convert_mpas` → `latlon.nc`. |

---

<a id="limited-area-walkthrough"></a>

## 🌍 Limited-Area Walkthrough

MPAS-Atmosphere runs regional simulations on **subsets of existing meshes**.
The toolkit covers the whole chain:

```mermaid
flowchart LR
    S["parent mesh<br/>x1.163842.static.nc"] -->|MPAS-Limited-Area| R["regional mesh<br/>conus.static.nc + graph.info"]
    R --> C1["① ICs<br/>init_atmosphere_model<br/><i>case 7, terrain blending</i>"]
    G["FILE: intermediates"] --> C1
    C1 --> I["init.nc"]
    I --> C2["② LBCs<br/>init_atmosphere_model<br/><i>case 9</i>"]
    G --> C2
    C2 --> L["lbc.*.nc"]
    I --> M["③ forecast<br/>atmosphere_model<br/><i>apply_lbcs = true</i>"]
    L --> M
    M --> O["output.*.nc 🎉"]
```

<details>
<summary><b>📖 Step-by-step</b> (click to expand)</summary>

**1 · Cache a parent mesh** (choose by resolution — see the [mesh table](https://mpas-dev.github.io/atmosphere/atmosphere_meshes.html)):

```bash
./mpas --mkdomain meshsrc --mesh x1.163842     # caches static + graph.info in ~/mpas/static
```

**2 · Cut your region** with [MPAS-Limited-Area](https://github.com/MPAS-Dev/MPAS-Limited-Area)
(needs Python 3 + `numpy` + `netCDF4`):

```bash
git clone https://github.com/MPAS-Dev/MPAS-Limited-Area
cd MPAS-Limited-Area && pip install -r requirements.txt
cat > conus.txt <<'EOF'
Name: conus
Type: custom
Point: 40.0, -100.0
50.0, -129.0
50.0, -65.0
20.0, -65.0
20.0, -129.0
EOF
./create_region conus.txt ~/mpas/static/x1.163842.static.nc   # → conus.static.nc + conus.graph.info
```

> ⚠️ Subset from **`static.nc`**, not a bare `grid.nc` — `init_atmosphere` can
> mis-interpolate static fields on non-convex or pole-spanning regions cut
> from grid files.

**3 · Register the case**:

```bash
./mpas --mkdomain conus --static /path/to/conus.static.nc
cp /path/to/conus.graph.info ~/mpas/run/conus/graph.info
```

**4 · Data & the three-stage run** — fetch GFS (chapter 4 of the User Guide
workflow), then edit the namelists per the
[User's Guide §8.2](https://www2.mmm.ucar.edu/projects/mpas/mpas_atmosphere_users_guide_8.4.2.pdf):

| Stage | Program | Namelist keys |
|:---|:---|:---|
| ① Initial conditions | `init_atmosphere_model` | `config_init_case = 7`, `config_met_prefix = 'FILE'`, **`config_blend_bdy_terrain = true`** |
| ② Lateral boundaries | `init_atmosphere_model` (again) | `config_init_case = 9`, `config_fg_interval` = your data step in seconds |
| ③ Forecast | `atmosphere_model` | **`config_apply_lbcs = true`**, `lbc_in` stream `input_interval` = LBC spacing |

</details>

---

## 📦 What Gets Built

| Component | Version | Role |
|:---|:---|:---|
| MPICH | 4.2.3 | MPI runtime |
| zlib · HDF5 | 1.3.1 · 1.14.5 | compression + low-level I/O (parallel) |
| netCDF-C / netCDF-Fortran | 4.9.2 / 4.6.1 | serial netCDF |
| PnetCDF · PIO 2 | 1.12.3 / 6.5 | parallel I/O |
| METIS | 5.1.0 | graph partitioning for MPI decomposition |
| WPS (ungrib) | 4.7.0 | GRIB2 → WPS intermediate files |
| convert_mpas | git | MPAS output → regular lat/lon grid |
| **MPAS-Model** | **8.4.2** | `atmosphere_model`, `init_atmosphere_model`, `build_tables` |
| MPAS-Data | 8.2 | WRF physics lookup tables |

<details>
<summary><b>🔬 MPAS-JEDI add-on</b> (<code>--jedi</code>, <code>--with-esmf</code>)</summary>

Builds the **JCSDA mpas-bundle 4.0.1** superbuild — JEDI 2026.1 components
(eckit, fckit, atlas, oops, vader, saber, CRTMv3, ioda, ufo, MPAS-Model,
mpas-jedi) — producing `mpasjedi_variational.x`, `mpasjedi_hofx.x`,
`mpasjedi_hofx3d.x`, `mpasjedi_enkf.x`, … in the bundle build's `bin/`.

- Requires `cmake ≥ 3.23`, `git`, `bison`, `flex`, **~10 GB extra**, 2–4 hours
- The installer pre-builds Qhull 8.0.2 (atlas needs the `Qhull::qhullcpp`
  imported target, which distro/conda packages don't export) and patches
  `-lgfortran` into `esmf.mk`'s `ESMF_F90LINKLIBS` (C++-driven links of the
  static `libesmf.a` otherwise fail)
- `--with-esmf` additionally builds ESMF 8.8.0
- Afterwards: `source ~/mpas/mpas-jedi-env.sh` (after `mpas-env.sh`)

</details>

---

## 🖥️ Requirements

| Requirement | Detail |
|:---|:---|
| 🐧 Platform | Linux x86_64, user account (no root) |
| 🔨 Compilers | `gcc` & `gfortran` ≥ 9, `make` |
| 🧩 CMake | ≥ 3.10 (≥ 3.20 for WPS ungrib, ≥ 3.23 with `--jedi`) |
| 📥 Downloads | `curl` **or** `wget`, `tar`, `xz` |
| 🐢 git | for convert_mpas (and MPAS-JEDI) |
| 💾 Disk · Time | ~6 GB · 30–120 min (with `--jedi`: ~15 GB · +2–4 h) |

Ubuntu/Debian one-liner: `sudo apt-get install build-essential gfortran cmake`
(plus `bison flex` for `--jedi`; `sudo` only for these OS packages, never for the install itself).

---

## 🗂️ After Installation

```
~/mpas/
├── bin/            mpirun, ncdump, gpmetis, ungrib.exe, convert_mpas, mpas
├── run/            run dir: executables, physics tables, templates,
│   └── <case>/     your cases (conus/, ...) + the ./mpas shortcut
├── src/            package sources · logs/ (per-stage build logs) · .stamps/
├── static/         mesh + static.nc cache (NCAR mesh library)
├── data/gfs/       shared GFS GRIB2 cache (per date/cycle)
├── wps/            WPS ungrib build (+ Vtables in share/wps/)
├── mpas-env.sh     environment: PATH, NETCDF, PNETCDF, PIO
└── .mpas-release   installed-release state
```

Resuming & updating:

```bash
./install_mpas.sh --continue          # resume an interrupted build from the stamps
./install_mpas.sh --list              # show available MPAS-Model releases
./install_mpas.sh --update            # move to the newest release (libs kept, MPAS rebuilt)
```

---

<a id="cli-reference"></a>

## 🧰 CLI Reference

<details>
<summary><b>🧭 Toolkit phases</b></summary>

| Flag | Meaning |
|:---|:---|
| `--mkdomain NAME` | create the case `$PREFIX/run/NAME` (combine with `--mesh` / `--static` / `--geog`) |
| `--mesh MESH` | mesh id like `x1.40962` — fetch graph.info + static file from the NCAR library |
| `--static FILE` | use an existing static file in the case |
| `--geog DIR` | record the WPS_GEOG static-data location |
| `--getdata gfs` | download GFS 0.25° pgrb2 GRIB2 from NOMADS |
| `--date/--cycle/--end/--step` | GFS controls (`YYYYMMDD`, `00\|06\|12\|18`, ≤ 240 h, multiple of step) |
| `--domain NAME` | target case for `--getdata` |
| `--run [NAME]` | init_atmosphere_model + atmosphere_model |
| `--post [NAME]` | quick-look + convert_mpas lat/lon conversion |
| `--tasks N` | MPI tasks for `--run` (default `min(cores, 8)`) |

</details>

<details>
<summary><b>📦 Build targets & variants</b></summary>

| Flag | Default | Meaning |
|:---|:---|:---|
| `--prefix DIR` | `$HOME/mpas` | install everything under DIR (alias `--homedir`) |
| `--jobs N` | all cores ≤ 16 | parallel build jobs |
| `--mpas-version V` | 8.4.2 | MPAS tag to build |
| `--precision single\|double` | double | MPAS real kind |
| `--no-metis` / `--no-wps` / `--no-convert` | all built | skip optional components |
| `--jedi [--with-esmf]` | off | also build MPAS-JEDI (+ ESMF) |
| `--bundle-tag V` | 4.0.1 | mpas-bundle tag |

</details>

<details>
<summary><b>🔄 Release management & sources</b></summary>

| Flag | Meaning |
|:---|:---|
| `--install VER\|current` | install a specific/newest release (`list`/`listall` to just list) |
| `--update [VER\|current]` | update an existing install; old source retired to `MPAS-Model-<ver>.old` |
| `--force` / `--continue` | rebuild stamped stages / resume from stamps |
| `--scour` | delete (not rename) the previous release's source tree on update |
| `--norefresh` | keep existing namelist/streams files in `$PREFIX/run` |
| `--import DIR` | import an existing MPAS run directory |
| `--repodir DIR` | take tarballs from a local repository first |
| `--nolocal` / `--savepkgs` | ignore cached tarballs / keep them after success |
| `--proxy HOST:PORT` | route downloads through a proxy |
| `--curl` / `--wget` | force the downloader |
| `--download-only` / `--url-check` | fetch tarballs only / verify every URL |

</details>

<details>
<summary><b>ℹ️ Information & maintenance</b></summary>

`--allyes` answer prompts · `--debug` shell trace + config dump ·
`--version` · `--flags` one-line flag list · `--help` the full guide

</details>

---

<a id="troubleshooting"></a>

## 🛠️ Troubleshooting

| Symptom | Likely cause | Fix |
|:---|:---|:---|
| `--mkdomain` warns *no static file yet* | neither `--mesh` nor `--static` given | re-run with one of them |
| `init_atmosphere` dies reading input | static-file name ≠ `input` stream template | check `streams.init_atmosphere`, relink |
| `ungrib.exe failed` | NOMADS throttling / cycle expired | re-run `--getdata` later; check `ungrib.log` |
| Forecast stops right after start | missing/mismatched LBCs | `config_apply_lbcs = true`; `lbc_in` interval = LBC spacing |
| Run falls back to 1 task | no `graph.info` / `graph.info.part.N` | copy the regional `graph.info` in; let `--run` call gpmetis |
| Build failure | interrupted / environment | `--continue`; read `$PREFIX/src/logs/<pkg>.log`; `--force` |
| I/O errors on fine meshes | 3-d fields > 4 GB (classic netCDF) | set `io_type` to `"pnetcdf,cdf5"` or `"netcdf4"` |

---

<a id="faq"></a>

## ❓ FAQ

<details>
<summary>Do I really not need root?</summary>

No. Every library and executable is installed under one user-owned prefix
(`$HOME/mpas` by default). You only need sudo for the *OS packages* listed in
Requirements, if they're missing.
</details>

<details>
<summary>An install got interrupted — did I lose everything?</summary>

No. Each completed stage is stamped under `$PREFIX/.stamps/`; re-run the same
command with `--continue` and only the missing stages rebuild.
</details>

<details>
<summary>How do I move to a newer MPAS release?</summary>

`./install_mpas.sh --update` — version-independent libraries are kept, only
MPAS is rebuilt; the previous source tree is retired to
`MPAS-Model-<ver>.old` (or deleted with `--scour`).
</details>

<details>
<summary>Can I use my own static file or mesh?</summary>

Yes — `--static FILE` puts any existing static file into the case; meshes
are cached under `$PREFIX/static/` and reused. `--geog DIR` records your
WPS_GEOG location for custom geogrid-generated static fields.
</details>

<details>
<summary>Where are the build logs?</summary>

`$PREFIX/src/logs/<package>.log` — one log per build stage; it's the first
place to look when a build fails (the installer prints the tail on failure).
</details>

<details>
<summary>Global or limited-area — which am I running?</summary>

A case made with `--mesh x1.N` runs the **whole globe** (no lateral
boundaries). The limited-area workflow needs the MPAS-Limited-Area subsetting
step — see the [walkthrough above](#limited-area-walkthrough).
</details>

---

## 📚 Resources

- 📖 [MPAS-Atmosphere Model User's Guide](https://www2.mmm.ucar.edu/projects/mpas/mpas_atmosphere_users_guide_8.4.2.pdf)
- 🕸️ [NCAR mesh downloads](https://mpas-dev.github.io/atmosphere/atmosphere_meshes.html) — mesh + static tarballs
- ✂️ [MPAS-Limited-Area](https://github.com/MPAS-Dev/MPAS-Limited-Area) — the supported regional-mesh tool
- 🛰️ [NOAA NOMADS](https://nomads.ncep.noaa.gov/) — GFS 0.25° GRIB2 source
- 🔬 [MPAS-JEDI documentation](https://www2.mmm.ucar.edu/projects/mpas/site/documentation/mpas_da.html)

---

<div align="center">

**`install → domain → data → run → post` — one script, the whole sky.** 🌤️

*If this toolkit saved you an afternoon of dependency wrangling, consider ⭐-ing the repo.*

</div>
