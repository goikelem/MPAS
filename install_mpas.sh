#!/usr/bin/env bash
#===============================================================================
#
#  install_mpas.sh
#
#  MPAS-Atmosphere end-to-end toolkit: installs the model and its complete
#  dependency stack, then carries a simulation all the way from data download,
#  through initial conditions and the forecast, up to post-processing --
#  modeled after the "whole life of a WRF setup" workflow of
#  https://github.com/goikelem/WRFall, but adapted to MPAS-Atmosphere.
#
#  The five phases of an MPAS "life":
#
#    1. install        build the stack + MPAS-A (+ WPS ungrib + convert_mpas)
#    2. domain         create a self-contained run directory for a mesh
#    3. data           download GFS GRIB2 (NOMADS subset or AWS full files)
#    4. run            ungrib -> (static) -> initial conditions -> forecast
#    5. post           remap to a lat-lon grid (convert_mpas) + quick-look PNGs
#
#  Typical session:
#
#    ./install_mpas.sh --install current --allyes     # 1. build everything
#    ./install_mpas.sh --mkdomain global120 --mesh x1.40962
#    cd $HOME/mpas/domains/global120                  # 2. domain is ready
#    ./mpas --getdata gfs --date 20261016 --cycle 00 --end 24
#    ./mpas --run auto                                # 3+4. ICs + forecast
#    ./mpas --post                                    # 5. latlon.nc + plots
#
#  The domain directory contains a small "./mpas" helper that forwards every
#  flag to this script with "--domain" bound, so you can work from inside the
#  domain exactly like the WRFall "./wrfall" helper (WRFall-parity).
#
#-------------------------------------------------------------------------------
#
#  Phase 1: INSTALL (build order per MPAS-Atmosphere User's Guide v8.4.2)
#
#    Ch.2 "Quick Start Guide":
#        1. MPI implementation (MPICH)          -> Guide Sec. 3.1
#        2. serial netCDF (C + Fortran)          -> Guide Sec. 3.2.1
#        3. parallel-netCDF (PnetCDF)            -> Guide Sec. 3.2.2
#        4. Parallel I/O (PIO 2.x)              -> Guide Sec. 3.2.3
#        5. (optional) METIS                    -> Guide Sec. 4.1
#        6. WPS 4.x (ungrib + rd_intermediate)  -> required by real-data ICs
#        7. MPAS-Model source                   -> https://mpas-dev.github.io/
#        8. init_atmosphere + atmosphere cores  -> Guide Sec. 3.3
#        9. convert_mpas + quick-look plotting  -> post-processing tools
#
#    All libraries are compiled with the SAME gcc/gfortran toolchain, as
#    required by Guide Sec. 3.1, and the NETCDF, PNETCDF and PIO environment
#    variables are set to the install prefix before MPAS is compiled.
#    PIO 2.x is built with -DPIO_ENABLE_TIMING=OFF and MPAS with
#    USE_PIO2=true, exactly as instructed by Guide Sec. 3.2.3 / 3.3.
#
#    WPS is built "ungrib-only" (configure --nowrf --build-grib2-libs; its
#    bundled zlib/libpng/JasPer are compiled in external/, so no extra
#    packages are needed). ungrib turns GFS GRIB2 into the WPS
#    "intermediate" files that MPAS init_atmosphere ingests, and
#    rd_intermediate reports how many first-guess levels those files hold
#    (config_nfglevels is set automatically). Use --no-wps to skip.
#
#    convert_mpas (github.com/mgduda/convert_mpas, the tool used by the
#    MPAS-A tutorials) interpolates native MPAS output onto a regular
#    lat-lon grid (latlon.nc); a numpy/matplotlib quick-look script is
#    installed as $PREFIX/bin/mpas_quicklook.py. Use --no-post-tools to skip.
#
#    --geog downloads the WPS_GEOG "geog_complete" bundle into $PREFIX/geog so
#    that "static" fields can be generated for meshes that have no
#    pre-generated static file (the variable-resolution meshes). If you
#    already have WPS_GEOG (e.g. from a WRFall/WRF install), pass
#    --geog-dir /path/to/WPS_GEOG instead. Quasi-uniform meshes ship
#    pre-generated static files from the MPAS mesh download page and need
#    no GEOG data.
#
#  Phase 2: DOMAINS  (--mkdomain NAME --mesh MESH)
#
#    A domain is a self-contained run directory ($PREFIX/domains/NAME) with:
#
#      domain.conf               settings written by --mkdomain
#      mpas                      helper that forwards to install_mpas.sh
#      namelist.atmosphere       editable copies of the MPAS templates,
#      namelist.init_atmosphere  patched with mesh/time defaults
#      streams.atmosphere        streams.init_atmosphere
#      links to init_atmosphere_model / atmosphere_model / build_tables
#      the mesh (grid.nc, graph.info, pre-computed graph.info.part.N files,
#               static.nc) fetched from the MPAS mesh download page
#      the WRF physics lookup tables (from MPAS-Data)
#      GFS_Input/YYYYMMDDHH/     downloaded GRIB2 files
#      ungrib/                   WPS intermediate files
#      mpas_output/YYYYMMDDHH/  forecast output, archived per cycle
#      post/YYYYMMDDHH/          latlon.nc files + plots/
#
#    --mesh accepts any mesh name from the MPAS mesh download page
#    (x1.40962 = 120 km, x1.163842 = 60 km, x1.655362 = 30 km, x4.163842 =
#    92-25 km, ...; see "--mesh list"). Model timestep (config_dt) defaults
#    to 6 x dx_km seconds per the tutorial guidance; override with --dt.
#    Custom meshes: --mesh-dir DIR with <name>.grid.nc / static.nc / graph.info
#
#  Phase 3: DATA  (--getdata gfs)
#
#    Downloads GFS 0.25-degree GRIB2 for a cycle into the domain. By default
#    files are subset through the NOMADS filter to just the variables that
#    Vtable.GFS needs (like WRFall does); --full fetches the complete files
#    from the NOAA AWS open-data bucket instead (larger, but it is the
#    fallback when NOMADS is unavailable, and the archive reaches further
#    back in time). Regional (limited-area) meshes are additionally subset
#    to the mesh extent + --margin degrees. Existing non-empty files are
#    skipped, so a failed batch can simply be re-run.
#
#  Phase 4: RUN  (--run [auto|YYYYMMDD CC HH])
#
#    Executes the full real-data pipeline for the domain (per MPAS-A
#    tutorial / Users Guide):
#       1. ungrib      GRIB2 -> WPS intermediate files (prefix GFS)
#       2. static      (only for meshes without a pre-generated static file;
#                      needs GEOG data: --geog or --geog-dir)
#       3. init        config_init_case = 7: vertical grid + met
#                      interpolation -> init.nc (nfglevels auto-detected)
#       4. lbcs        config_init_case = 9 (regional meshes only)
#       5. sfc update  config_init_case = 8 (only with --sst-update and
#                      user-supplied SST: intermediate files)
#       6. forecast    atmosphere_model with MPAS_NP MPI ranks (a matching
#                      graph.info.part.N file is used if the mesh provides
#                      one, otherwise it is computed with gpmetis);
#                      history/diag files are archived to
#                      mpas_output/YYYYMMDDHH/ at the end
#
#    "auto" uses the newest downloaded cycle; hours default to the amount of
#    GRIB data present (24 for global meshes). INIT_NP ranks parallelize the
#    init stages (default 1, as recommended by the Users Guide).
#
#  Phase 5: POST-PROCESSING  (--post [all|diag|history])
#
#    convert_mpas remaps each output file of a cycle onto a regular lat-lon
#    grid (--res DEG, default 0.5; --bbox W E S N for a region) and the
#    installed quick-look script draws standard panels (2-m temperature, MSLP,
#    precipitation, CAPE, 10-m winds, 500-hPa height, simulated reflectivity)
#    into post/<cycle>/plots/*.png. convert_mpas is the tool recommended by
#    the MPAS-A tutorial for this step; the plotting uses only numpy +
#    matplotlib if they are installed for python3.
#
#-------------------------------------------------------------------------------
#
#  MPAS-JEDI (optional, --jedi):
#    Also builds the MPAS data-assimilation system using the JCSDA
#    "mpas-bundle" CMake superbuild - the build method recommended by the
#    MPAS-DA documentation
#    (https://www2.mmm.ucar.edu/projects/mpas/site/documentation/mpas_da.html)
#    and by the JEDI documentation. The bundle clones and builds the pinned
#    JEDI 2026.1 components at CMake configure time: jedi-cmake, eckit 1.24.4,
#    fckit 0.11.0, atlas 0.34.0, oops 1.13.0, vader 1.10.0, saber 1.13.0,
#    CRTMv3 v3.1.4, ioda 2.12.0, ufo, MPAS-Model v8.4.1 (the bundle's own
#    pin, independent of --mpas-version) and mpas-jedi (release/4.0.1),
#    producing the mpasjedi_variational.x / mpasjedi_hofx*.x tools.
#    Extra external prerequisites built by this script for --jedi:
#    ecbuild 3.7.2, expat, udunits 2.2.28, gsl-lite 0.37.0, Eigen 3.4.0,
#    netCDF-C++ 4.3.1, LAPACK 3.12.1 and Boost 1.84.0, plus optionally
#    ESMF 8.8.0 (--with-esmf, optional MPAS-JEDI interface). Requires git,
#    cmake >= 3.23, ~10 GB extra disk; the bundle build takes ~2-4 hours.
#
#-------------------------------------------------------------------------------
#
#  MPAS release management
#    --install VER|current   install release VER ('current' = newest release
#                            found on GitHub; 'list'/'listall' list releases)
#    --update [VER|current]  update an existing installation to a newer
#                            release (default: newest available). Unchanged
#                            libraries are kept (stamps); only MPAS itself is
#                            rebuilt. The previous source tree is retired to
#                            MPAS-Model-<ver>.old (deleted with --scour).
#    --list / --listall      list the available MPAS-Model releases, then exit
#    --continue              resume an interrupted install from the stamps
#    --repodir DIR           take package tarballs from a local repository
#                            directory before falling back to the mirrors
#    --nolocal               ignore cached tarballs and re-download everything
#    --savepkgs              keep the tarballs after a successful install
#                            (default: they are removed to free disk space)
#    --nounpack              alias of --download-only
#    --proxy HOST:PORT       route all downloads through an HTTP(S) proxy
#    --curl / --wget         force a specific downloader (default: auto)
#    --homedir DIR           alias of --prefix
#    --import DIR            import an existing MPAS run directory into
#                            $PREFIX/run/<name> after the build (repeatable)
#    --norefresh             do not overwrite existing namelist/streams files
#                            in $PREFIX/run when refreshing it
#    --allyes                answer "yes" to the confirmation prompt
#                            (non-interactive sessions skip the prompt)
#    --debug                 shell xtrace plus a configuration dump
#    --version               print the installer version
#    --flags                 compact one-line list of all flags
#    --status                report what is installed, plus meshes/domains
#    The installed release is recorded in $PREFIX/.mpas-release; redundant
#    installs of the same release and downgrade attempts are refused with
#    guidance unless --force is passed.
#
#  Stack versions (editable in the VERSIONS block below):
#    MPICH 4.2.3 | zlib 1.3.1 | HDF5 1.14.5 | netCDF-C 4.9.2
#    netCDF-Fortran 4.6.1 | PnetCDF 1.12.3 | PIO pio2_6_5 | METIS 5.1.0
#    WPS 4.7.0 (ungrib) | convert_mpas (mgduda, master)
#    MPAS-Model 8.4.2 | MPAS-Data 8.2 (WRF physics lookup tables)
#    [--jedi] mpas-bundle 4.0.1 | ecbuild 3.7.2 | expat 2.6.4
#             udunits 2.2.28 | gsl-lite 0.37.0 | Eigen 3.4.0
#             netCDF-C++ 4.3.1 | LAPACK 3.12.1 | Boost 1.84.0 | [ESMF 8.8.0]
#
#  Requirements:  gcc >= 9, gfortran >= 9, make, cmake >= 3.10
#                 (>= 3.23 with --jedi), curl or wget, tar/xz,
#                 git and python3 (with --jedi), ~5 GB free disk
#                 (+ ~10 GB with --jedi), 30-90 minutes
#                 (+ ~2-4 hours with --jedi). No root privileges needed.
#                 --post plotting additionally wants python3 with
#                 numpy + matplotlib (any user-level install is fine).
#
#  Usage:
#    ./install_mpas.sh [options]                  # build the default release
#    ./install_mpas.sh --list                     # show available releases
#    ./install_mpas.sh --install current         # install the newest release
#    ./install_mpas.sh --update --allyes          # update an existing install
#    ./install_mpas.sh --mkdomain g120 --mesh x1.40962   # + domain
#    ./install_mpas.sh --getdata gfs --domain g120 --date 20261016 --end 24
#    ./install_mpas.sh --run auto --domain g120   # ICs + 24 h forecast
#    ./install_mpas.sh --post --domain g120       # latlon.nc + quick-look PNGs
#    ./install_mpas.sh --jedi --with-esmf         # + MPAS-JEDI data assimilation
#
#  Options - build targets and variants:
#    --prefix DIR       install everything under DIR      [default: $HOME/mpas]
#    --homedir DIR      alias of --prefix
#    --jobs N           parallel build jobs               [default: all cores]
#    --mpas-version V   MPAS tag to build (no leading v)  [default: 8.4.2]
#    --precision P      MPAS real kind: single|double     [default: double]
#    --no-metis         skip the optional METIS package
#    --no-wps           skip the WPS/ungrib build (real-data runs need it)
#    --no-post-tools    skip convert_mpas + quick-look script
#    --wps-version V    WPS release to build              [default: 4.7.0]
#    --convert-mpas-ref R   convert_mpas branch/tag       [default: master]
#    --geog             also download WPS_GEOG (geog_complete, ~2.8 GB) so
#                       "static" files can be generated for any mesh
#    --geog-dir DIR     use an existing WPS_GEOG directory instead
#    --jedi             also build MPAS-JEDI via the JCSDA mpas-bundle
#    --bundle-tag V     mpas-bundle tag to build         [default: 4.0.1]
#    --with-esmf        also build ESMF for the --jedi MPAS (optional)
#
#  Options - domains (phase 2):
#    --mkdomain NAME    create $PREFIX/domains/NAME (letters/digits/._- only)
#    --mesh NAME        MPAS mesh for the domain (x1.40962, x4.163842, ...);
#                       '--mesh list' shows the catalog, and a name not in
#                       the catalog is still fetched from the mesh page
#    --mesh-dir DIR     use mesh files from DIR instead of downloading
#                       (expects <mesh>.grid.nc / static.nc / graph.info)
#    --dt SECONDS       model timestep (default: 6 x dx_km, see --mesh list)
#    --vert-levels N    config_nvertlevels for the init core [default: 55]
#    --out-interval H   history/diag output interval in hours [default: 6]
#    --lbc-interval H   hours between lateral boundary files [default: 6]
#    --suite NAME       MPAS physics suite: mesoscale_reference |
#                       convection_permitting [auto: dx <= 8 km -> permitting]
#
#  Options - data / run / post (phases 3-5):
#    --domain NAME|DIR  domain to operate on (default: current directory if
#                       it holds a domain.conf, like the ./mpas helper)
#    --getdata gfs      download GFS 0.25 deg GRIB2 into the domain
#    --date YYYYMMDD    forecast start date (UTC)   [default: today UTC]
#    --cycle HH         model cycle 00|06|12|18    [default: 00]
#    --start N          first forecast hour        [default: 0]
#    --end N            last forecast hour         [default: 24]
#    --step N           hours between GRIB files   [default: 6]
#    --margin DEG       degrees around a regional mesh extent [default: 1.0]
#    --bbox W E S N     explicit download area (regional meshes)
#    --full / --subset  AWS full files / NOMADS variable subset [default:
#                       subset, falls back to AWS full automatically]
#    --run [auto|YYYYMMDD CC HH]  run the pipeline (ICs + forecast)
#    --hours N          forecast hours for --run (overrides auto)
#    --np N             MPI ranks for atmosphere_model (default: 4 if the
#                       mesh ships a matching part file, else 1; env MPAS_NP)
#    --spechumd         ingest specific humidity (SPFH) instead of RH
#    --fg-levels N      override the auto-detected config_nfglevels
#    --vtable FILE      custom ungrib Vtable (advanced; default Vtable.GFS)
#    --met-prefix P     intermediate-file prefix [default: GFS]
#    --sst-update       build an SST/sea-ice update file (case 8) from
#                       SST:YYYY-MM-DD_HH intermediate files in --sst-dir
#    --sst-dir DIR      directory holding the SST intermediate files
#    --sst-interval S   seconds between SST files [default: 86400]
#    --post [MODE]      post-process a cycle: all|diag|history [default: diag]
#    --res DEG          convert_mpas target resolution [default: 0.5]
#    --fields FILE      include_fields list for convert_mpas
#    --no-plot          convert only, skip the quick-look PNGs
#
#  Options - MPAS release management:
#    --install VER|current   install release VER ('current' = newest; add
#                            'list' or 'listall' to only list releases)
#    --update [VER|current]  update an existing install to VER (default newest)
#    --list / --listall      list available MPAS-Model releases, then exit
#    --continue              resume an interrupted install from the stamps
#    --force                 rebuild stages even if stamps/state say installed
#    --scour                 on update, delete the old source tree instead of
#                            renaming it to MPAS-Model-<ver>.old
#    --norefresh             keep existing namelist/streams files in $PREFIX/run
#    --import DIR            import an existing MPAS run directory (repeatable)
#
#  Options - package sources and downloads:
#    --repodir DIR       take tarballs from a local repository before mirrors
#    --nolocal           re-download even when tarballs are cached
#    --savepkgs          keep tarballs after success (default: removed)
#    --proxy HOST:PORT   route downloads through an HTTP(S) proxy
#    --curl / --wget     force a specific downloader (default: auto-detect)
#    --download-only     fetch all tarballs, build nothing (alias: --nounpack)
#    --url-check         verify every download URL, then exit
#
#  Options - information and automation:
#    --allyes            answer yes to prompts (non-interactive sessions skip)
#    --debug             shell trace + configuration dump
#    --version           print the installer version
#    --flags             compact one-line list of all flags
#    --help              show this help
#
#  After a successful run:
#    source $PREFIX/mpas-env.sh   # sets PATH, NETCDF, PNETCDF, PIO
#    run directory:               $PREFIX/run
#    domains:                      $PREFIX/domains/<name> (each with ./mpas)
#    [--jedi] then source $PREFIX/mpas-jedi-env.sh for the DA tools
#             (mpasjedi_variational.x, mpasjedi_hofx3d.x, ... in the
#             bundle build directory's bin/)
#
#===============================================================================

#--------------------------- shell strictness ---------------------------------
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi
set -euo pipefail

#--------------------------- versions and URLs --------------------------------
# Every URL below was verified reachable at the time this script was written.
MPICH_VERSION=4.2.3
ZLIB_VERSION=1.3.1
HDF5_VERSION=1.14.5
NETCDF_C_VERSION=4.9.2
NETCDF_F_VERSION=4.6.1
PNETCDF_VERSION=1.12.3
PIO_VERSION=pio2_6_5          # PIO 2.x tag in NCAR/ParallelIO
METIS_VERSION=5.1.0
WPS_VERSION=4.7.0             # ungrib + rd_intermediate come from here
CONVERT_MPAS_REF=master       # github.com/mgduda/convert_mpas branch/tag
MPAS_VERSION=8.4.2
MPAS_DATA_VERSION=8.2         # MPAS-Data tag with the WRF physics lookup tables
                              # (matches checkout_data_files.sh in the MPAS tree)

# ---- MPAS-JEDI (data assimilation) stack, built when --jedi is given ------
# MPAS-JEDI itself is built from the JCSDA mpas-bundle CMake superbuild,
# which clones the pinned JEDI components (jedi-cmake, eckit, fckit, atlas,
# oops, vader, saber, CRTMv3, ioda, ufo, MPAS-Model, mpas-jedi) at CMake
# configure time. The packages below are the extra external prerequisites
# that the bundle expects from the environment.
BUNDLE_VERSION=4.0.1          # mpas-bundle tag: JEDI 2026.1, MPAS-Model v8.4.1
ECBUILD_VERSION=3.7.2         # >= 3.5 required by mpas-bundle
EXPAT_VERSION=2.6.4           # required by udunits
UDUNITS_VERSION=2.2.28        # >= 2.2.0 required by ioda
GSL_LITE_VERSION=0.37.0       # required by ioda/ufo
EIGEN_VERSION=3.4.0           # required by oops/saber/vader
NETCDF_CXX_VERSION=4.3.1      # netCDF C++ interface required by ioda
LAPACK_VERSION=3.12.1         # reference BLAS+LAPACK required by oops/saber
BOOST_VERSION=1.84.0          # >= 1.64 required by ioda/oops/ufo/mpas-jedi
ESMF_VERSION=8.8.0            # optional (--with-esmf); >= 8.3.0 for MPAS-JEDI

MPICH_URLS=(
    "https://www.mpich.org/static/downloads/${MPICH_VERSION}/mpich-${MPICH_VERSION}.tar.gz"
    "https://www.mpich.org/static/downloads/4.1.2/mpich-4.1.2.tar.gz"
)
ZLIB_URLS=(
    "https://github.com/madler/zlib/releases/download/v${ZLIB_VERSION}/zlib-${ZLIB_VERSION}.tar.gz"
)
HDF5_URLS=(
    "https://support.hdfgroup.org/releases/hdf5/v1_14/v1_14_5/downloads/hdf5-${HDF5_VERSION}.tar.gz"
)
NETCDF_C_URLS=(
    "https://downloads.unidata.ucar.edu/netcdf-c/${NETCDF_C_VERSION}/netcdf-c-${NETCDF_C_VERSION}.tar.gz"
)
NETCDF_F_URLS=(
    "https://downloads.unidata.ucar.edu/netcdf-fortran/${NETCDF_F_VERSION}/netcdf-fortran-${NETCDF_F_VERSION}.tar.gz"
)
PNETCDF_URLS=(
    "https://parallel-netcdf.github.io/Release/pnetcdf-${PNETCDF_VERSION}.tar.gz"
)
PIO_URLS=(
    "https://github.com/NCAR/ParallelIO/archive/refs/tags/${PIO_VERSION}.tar.gz"
)
# Upstream glaros.dtc.umn.edu fetch links are currently broken, so we use the
# pristine Debian "orig" tarball of METIS 5.1.0 (identical upstream sources,
# extracts to metis-5.1.0/).
METIS_URLS=(
    "https://deb.debian.org/debian/pool/main/m/metis/metis_5.1.0.dfsg.orig.tar.xz"
    "http://archive.ubuntu.com/ubuntu/pool/universe/m/metis/metis_5.1.0.dfsg.orig.tar.xz"
)
# The MPAS tarball URL is built at fetch time (not in an array here) because
# --mpas-version / --install / --update can change the release after startup.
MPAS_DATA_URLS=(
    "https://github.com/MPAS-Dev/MPAS-Data/archive/refs/tags/v${MPAS_DATA_VERSION}.tar.gz"
)

# ---- workflow stack URLs (run --url-check to verify) ------------------------
WPS_URLS=(
    "https://github.com/wrf-model/WPS/archive/refs/tags/v${WPS_VERSION}.tar.gz"
)
CONVERT_MPAS_URLS=(
    "https://github.com/mgduda/convert_mpas/archive/refs/heads/${CONVERT_MPAS_REF}.tar.gz"
)
# MPAS meshes: every entry of the mesh download page
# https://www2.mmm.ucar.edu/projects/mpas/site/downloads/meshes.html
MPAS_MESH_BASE="https://www2.mmm.ucar.edu/projects/mpas/atmosphere_meshes"
# WPS_GEOG terrestrial data (for "static" file generation on meshes that do
# not ship a pre-generated static file; ~2.8 GB download)
GEOG_URLS=(
    "https://www2.mmm.ucar.edu/wrf/src/wps_files/geog_complete.tar.gz"
)
# GFS 0.25-deg GRIB2: NOMADS variable/area filter (subset, current cycles)
# and the NOAA AWS open-data bucket (full files, long archive, no rate limit)
GFS_NOMADS_FILTER="https://nomads.ncep.noaa.gov/cgi-bin/filter_gfs_0p25.pl"
GFS_AWS_BASE="https://noaa-gfs-bdp-pds.s3.amazonaws.com/gfs"
GFS_RES="0p25"
# Variable set of WPS Vtable.GFS (what ungrib must find in the GRIB2 files)
GFS_VARS="HGT ICEC LAND MSLET PRES RH SNOD SOILW TMP TSOIL UGRD VGRD WEASD"
GFS_PLEVS="1000 975 950 925 900 850 800 750 700 650 600 550 500 450 400 350 300 250 200 150 100 70 50 40 30 20 15 10 7 5 3 2 1 0.7 0.4 0.2 0.1 0.07 0.04 0.02 0.01"
GFS_OLEVS="2_m_above_ground 10_m_above_ground surface mean_sea_level 0-0.1_m_below_ground 0.1-0.4_m_below_ground 0.4-1_m_below_ground 1-2_m_below_ground max_wind tropopause"

# ---- MPAS-JEDI stack URLs (run --url-check to verify) ----------------------
ECBUILD_URLS=(
    "https://github.com/ecmwf/ecbuild/archive/refs/tags/${ECBUILD_VERSION}.tar.gz"
)
EXPAT_URLS=(
    "https://github.com/libexpat/libexpat/releases/download/R_${EXPAT_VERSION//./_}/expat-${EXPAT_VERSION}.tar.gz"
)
UDUNITS_URLS=(
    "https://downloads.unidata.ucar.edu/udunits/${UDUNITS_VERSION}/udunits-${UDUNITS_VERSION}.tar.gz"
    "https://archive.unidata.ucar.edu/downloads/udunits/udunits-${UDUNITS_VERSION}.tar.gz"
)
GSL_LITE_URLS=(
    "https://github.com/gsl-lite/gsl-lite/archive/refs/tags/v${GSL_LITE_VERSION}.tar.gz"
)
EIGEN_URLS=(
    "https://gitlab.com/libeigen/eigen/-/archive/${EIGEN_VERSION}/eigen-${EIGEN_VERSION}.tar.gz"
)
NETCDF_CXX_URLS=(
    "https://github.com/Unidata/netcdf-cxx4/archive/refs/tags/v${NETCDF_CXX_VERSION}.tar.gz"
)
LAPACK_URLS=(
    "https://github.com/Reference-LAPACK/lapack/archive/refs/tags/v${LAPACK_VERSION}.tar.gz"
)
BOOST_URLS=(
    "https://archives.boost.io/release/${BOOST_VERSION}/source/boost_${BOOST_VERSION//./_}.tar.gz"
    "https://sourceforge.net/projects/boost/files/boost/${BOOST_VERSION}/boost_${BOOST_VERSION//./_}.tar.gz/download"
)
ESMF_URLS=(
    "https://github.com/esmf-org/esmf/archive/refs/tags/v${ESMF_VERSION}.tar.gz"
)
MPAS_BUNDLE_GIT="https://github.com/JCSDA/mpas-bundle.git"
# MPAS release listing sources (MPAS-Model tags on GitHub):
MPAS_TAGS_GIT="https://github.com/MPAS-Dev/MPAS-Model.git"
MPAS_TAGS_API="https://api.github.com/repos/MPAS-Dev/MPAS-Model/tags?per_page=100"

#--------------------------- defaults -----------------------------------------
PREFIX="${MPAS_PREFIX:-$HOME/mpas}"
JOBS="${JOBS:-0}"                       # 0 = auto-detect in preflight
MPAS_VER_CLI=""
PRECISION="double"
WITH_METIS=true
WITH_WPS=true
WITH_POST_TOOLS=true
WITH_GEOG=false
GEOG_DIR_CLI=""
WPS_VER_CLI=""
CONVERT_MPAS_REF_CLI=""
WITH_JEDI=false
WITH_ESMF=false
BUNDLE_TAG_CLI=""
DOWNLOAD_ONLY=false
URL_CHECK=false
FORCE=false

# ---- domain workflow state -----
MESH_ARG=""             # value of --mesh (name | list)
MESH_DIR_ARG=""          # value of --mesh-dir
MKDOMAIN_ARG=""           # value of --mkdomain
DOMAIN_ARG=""             # value of --domain (name or path)
GETDATA_ARG=""            # value of --getdata (source)
RUN_ARGS=""               # positional tokens collected after --run
POST_ARG=""               # value of --post (all|diag|history)
POST_CYCLE=""             # resolved cycle for --post
IC_DATE=""                # --date YYYYMMDD
IC_CYCLE="00"             # --cycle
IC_START=0                # --start
IC_END=24                 # --end
IC_STEP=6                 # --step
IC_HOURS=""               # --hours (forecast length for --run)
GFS_FULL=false            # --full
GFS_MARGIN="1.0"          # --margin
BBOX_ARG=""               # --bbox "W E S N"
DT_ARG=""                 # --dt
VERT_LEVELS=55            # --vert-levels
OUT_INTERVAL=6            # --out-interval (hours)
LBC_INTERVAL=6            # --lbc-interval (hours)
SUITE_ARG=""              # --suite
NP_ARG=""                 # --np
FG_LEVELS_ARG=""          # --fg-levels
SPECHUMD=false            # --spechumd
VTABLE_ARG=""             # --vtable
MET_PREFIX="GFS"          # --met-prefix
SST_UPDATE=false           # --sst-update
SST_DIR_ARG=""             # --sst-dir
SST_INTERVAL=86400         # --sst-interval
POST_RES="0.5"            # --res
POST_FIELDS=""            # --fields
POST_PLOT=true            # --no-plot
STATUS_MODE=false         # --status

# ---- MPAS release management -----
SCRIPT_VERSION="3.0.0"
INSTALL_ARG=""          # value of --install (release|current|list|listall)
UPDATE_ARG=""           # value of --update  (release|current|list|listall)
INSTALL_MODE=false
UPDATE_MODE=false
LIST_MODE=""            # "list" | "listall" when only listing releases
CONTINUE=false
ALLYES=false
DEBUG=false
SCOUR=false
NOREFRESH=false
NOLOCAL=false
SAVEPKGS=false
FORCE_CURL=false
FORCE_WGET=false
PROXY_ARG=""
REPO_DIR=""
IMPORT_DIRS=()
STATE_FILE=""           # set in stage_preflight
INSTALLED_RELEASE=""    # MPAS release recorded in $STATE_FILE
MPAS_TAGS_CACHE=""
FETCHER=""

MPAS_JEDI_BUILD=""     # bundle build dir, set by build_mpas_jedi
ESMFMKFILE=""          # set by build_esmf

STAMP_DIR=""   # set after prefix validation
SRC_DIR=""
TARBALL_DIR=""
LOG_DIR=""
MESH_DIR=""            # $PREFIX/meshes
DOMAINS_DIR=""         # $PREFIX/domains
GEOG_DATA_DIR=""       # $PREFIX/geog or --geog-dir
WPS_SRC=""             # $SRC_DIR/WPS-<ver>
MPAS_SRC=""

# domain state (filled by resolve_domain)
DOMAIN_DIR=""
DOMAIN_NAME=""
D_MESH=""              # mesh base name, e.g. x1.40962
D_MESH_DIR=""          # directory holding the mesh files
D_DT=""                # seconds
D_DX_KM=""             # nominal spacing (informational)
D_REGIONAL=""          # true|false|unknown
D_SUITE=""             # physics suite

CURRENT_STAGE="init"

#--------------------------- logging helpers ----------------------------------
# ANSI colors are generated at runtime with printf so that no raw escape
# sequences appear as literals in this file (raw literals can be mangled by
# editors, version-control filters or file transfers). Colors are enabled
# only when BOTH stdout and stderr are terminals, so redirected/piped runs
# produce clean, color-free log files.
if [ -t 1 ] && [ -t 2 ]; then
    ansi() { printf '\033[%sm' "$1"; }
    C_INFO=$(ansi '1;32'); C_WARN=$(ansi '1;33'); C_ERR=$(ansi '1;31'); C_END=$(ansi '0')
else
    C_INFO=""; C_WARN=""; C_ERR=""; C_END=""
fi
log()  { printf '%s[install_mpas]%s %s\n' "$C_INFO" "$C_END" "$*"; }
warn() { printf '%s[install_mpas] WARNING:%s %s\n' "$C_WARN" "$C_END" "$*" >&2; }
die()  { printf '%s[install_mpas] ERROR:%s %s\n' "$C_ERR" "$C_END" "$*" >&2; exit 1; }

fail_with_log() {
    # fail_with_log <message> <logfile>  -- show log tail, then exit
    local msg="$1" lg="$2"
    echo "" >&2
    warn "$msg -- last 40 lines of $lg:"
    tail -n 40 "$lg" >&2 || true
    die "$msg (full log: $lg)"
}

on_err() {
    local rc=$1
    die "command failed (exit $rc) during stage [$CURRENT_STAGE] near line $LINENO"
}
trap 'on_err $?' ERR

on_int() {
    # MPAS interrupt handler: progress already made stays recorded in
    # the stamps, so a later re-run with --continue resumes where this stopped
    echo
    warn "installation interrupted during stage [$CURRENT_STAGE]"
    log "completed stages are stamped under ${STAMP_DIR:-$PREFIX} -"
    log "re-run the same command (add --continue) to resume where this left off"
    exit 130
}
trap 'on_int' INT

#--------------------------- MPAS release management ---------------------
# are discovered from the MPAS-Model GitHub repository, the installed release
# is tracked in $PREFIX/.mpas-release, and redundant installs / downgrades are
# refused with guidance unless --force is passed.

fetch_remote_tags() {
    # prints every numeric MPAS-Model release tag (leading 'v' stripped),
    # sorted oldest -> newest; returns non-zero when nothing could be fetched
    if [ -n "$MPAS_TAGS_CACHE" ]; then
        printf '%s\n' "$MPAS_TAGS_CACHE"
        return 0
    fi
    local tags=""
    if command -v git >/dev/null 2>&1; then
        tags=$(git ls-remote --tags "$MPAS_TAGS_GIT" 2>/dev/null \
               | awk -F'/' '/refs\/tags\//{print $NF}' \
               | grep -v '\^{}' | sed 's/^[vV]//' || true)
    fi
    if [ -z "$tags" ] && command -v curl >/dev/null 2>&1; then
        tags=$(curl -fsSL --max-time 30 "$MPAS_TAGS_API" 2>/dev/null \
               | grep -o '"name": *"[^"]*"' \
               | sed 's/"name": *"//;s/"$//;s/^[vV]//' || true)
    elif [ -z "$tags" ] && command -v wget >/dev/null 2>&1; then
        tags=$(wget -qO- -T 30 "$MPAS_TAGS_API" 2>/dev/null \
               | grep -o '"name": *"[^"]*"' \
               | sed 's/"name": *"//;s/"$//;s/^[vV]//' || true)
    fi
    tags=$(printf '%s\n' "$tags" | grep -E '^[0-9]+(\.[0-9]+)+$' | sort -uV || true)
    if [ -z "$tags" ]; then
        return 1
    fi
    MPAS_TAGS_CACHE="$tags"
    printf '%s\n' "$tags"
}

resolve_latest_release() {
    # prints the newest available MPAS-Model release (the --install/--update
    # "current" target)
    local latest=""
    latest=$(fetch_remote_tags | tail -n 1)
    [ -n "$latest" ] || die "could not determine the newest MPAS-Model release from GitHub (network trouble?) - use --mpas-version <tag> to build a specific tag instead"
    printf '%s' "$latest"
}

release_exists() {
    fetch_remote_tags | grep -qx "$1"
}

release_lt() {
    # release_lt A B -> returns 0 (true) when version A sorts before B
    local a="$1" b="$2"
    [ "$a" = "$b" ] && return 1
    [ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n 1)" = "$a" ]
}

list_releases() {
    # list_releases <list|listall>   (MPAS "--install list" equivalent)
    local mode="${1:-list}" total tags
    log "querying the available MPAS-Model releases from $MPAS_TAGS_GIT ..."
    tags=$(fetch_remote_tags) \
        || die "could not retrieve the MPAS-Model release list from GitHub - check the network and try again"
    total=$(printf '%s\n' "$tags" | wc -l)
    echo
    echo " Available MPAS-Model releases (newest first):"
    echo
    if [ "$mode" = "listall" ]; then
        printf '%s\n' "$tags" | sort -Vr | sed 's/^/   /'
        echo
        log "$total release(s) available"
    else
        printf '%s\n' "$tags" | sort -Vr | head -n 30 \
            | awk 'NR==1{printf "   %s   <- latest\n", $1; next} {printf "   %s\n", $1}'
        echo
        log "showing the latest 30 of $total release(s) - use --listall (or --install listall) for the full list"
    fi
    echo
    log "install one with: ./install_mpas.sh --install <release>   (or --install current)"
}

print_version() {
    echo "install_mpas.sh $SCRIPT_VERSION - MPAS-Atmosphere end-to-end toolkit"
    echo "(install -> domain -> data -> run -> post-processing) + release management"
    echo "default MPAS release: $MPAS_VERSION | default prefix: $PREFIX"
    exit 0
}

#--------------------------- usage --------------------------------------------
usage() {
    sed -n '3,/^#=\{1,\}$/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
    exit 0
}

#--------------------------- compact flag list (MPAS --flags) ------------------
print_flags() {
    cat <<'FLAGLIST'
install_mpas.sh flags:

  releases (MPAS-style package management):
    --install VER|current   install release VER ('current' = newest available;
                            'list'/'listall' just list the releases)
    --update [VER|current]  update an existing install to VER (default newest)
    --list / --listall      list available MPAS-Model releases and exit
    --mpas-version V        build tag V directly (no release checks)
    --force                 rebuild even if stamps/state say it is installed
    --continue              resume an interrupted install from the stamps
    --scour                 on update, DELETE the old source tree instead of
                            renaming it to MPAS-Model-<ver>.old
    --norefresh             on rebuild, keep existing namelist/streams files
                            in $PREFIX/run

  domains / data / run / post (the workflow):
    --mkdomain NAME        create $PREFIX/domains/NAME (with --mesh MESH)
    --mesh NAME|list        MPAS mesh for the domain (catalog + download)
    --mesh-dir DIR          use mesh files from DIR (custom meshes)
    --dt S | --vert-levels N | --out-interval H | --lbc-interval H | --suite S
    --domain NAME|DIR       domain to operate on (default: current dir)
    --getdata gfs           download GFS 0.25 GRIB2 (--date --cycle --start
                           --end --step --margin --bbox --full/--subset)
    --run [auto|YYYYMMDD CC HH]   ungrib -> ICs -> (LBCs) -> forecast
                           (--hours N, --np N / MPAS_NP, --spechumd,
                            --fg-levels N, --vtable FILE, --met-prefix P)
    --post [all|diag|history]     convert_mpas -> latlon.nc + quick-look PNGs
                           (--res DEG, --bbox W E S N, --fields FILE, --no-plot)
    --sst-update [--sst-dir DIR --sst-interval S]   SST update file (case 8)

  package sources:
    --repodir DIR           take tarballs from a local repository first
    --nolocal               ignore cached tarballs and re-download everything
    --savepkgs              keep the tarballs after a successful install
                            (default: tarballs are removed to free disk)
    --proxy HOST:PORT       route downloads through an HTTP(S) proxy
    --curl / --wget         force the downloader instead of auto-detecting

  targets and variants:
    --prefix DIR            install prefix [$HOME/mpas] (alias: --homedir)
    --jobs N                parallel build jobs
    --precision P           MPAS real kind: single|double
    --no-metis              skip the optional METIS package
    --no-wps                skip WPS/ungrib (real-data runs need it)
    --no-post-tools         skip convert_mpas + quick-look script
    --geog / --geog-dir DIR WPS_GEOG data for static-file generation
    --jedi                  also build MPAS-JEDI via the JCSDA mpas-bundle
    --bundle-tag V          mpas-bundle tag [4.0.1]
    --with-esmf             also build ESMF (requires --jedi)
    --import DIR            import an existing MPAS run directory after the
                            build into $PREFIX/run/<name> (repeatable)

  information / maintenance:
    --status                report installs, meshes and domains
    --download-only         fetch all packages, build nothing (alias: --nounpack)
    --url-check             verify every download URL, then exit
    --allyes                answer yes to all prompts (automated installs)
    --debug                 shell trace + configuration dump
    --version               print the installer version
    --flags                  this list (--help shows the full guide)
FLAGLIST
    exit 0
}

#--------------------------- argument parsing ---------------------------------
# Value-taking options consume the next token only when it does not start
# with '-', so "--install --jedi" is still parsed as "--install current --jedi"
take_value() {
    # returns 0 when $2 exists, is non-empty and does not start with '-'
    if [ $# -ge 2 ] && [ -n "$2" ] && [ "${2#-}" = "$2" ]; then
        return 0
    fi
    return 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix|--homedir)
            take_value "$@" || die "--prefix requires a directory argument"
            PREFIX="$2"; shift 2 ;;
        --jobs)
            take_value "$@" || die "--jobs requires an integer argument"
            JOBS="$2"; shift 2 ;;
        --mpas-version)
            take_value "$@" || die "--mpas-version requires a version argument"
            MPAS_VER_CLI="$2"; shift 2 ;;
        --precision)
            take_value "$@" || die "--precision requires 'single' or 'double'"
            PRECISION="$2"; shift 2 ;;
        --no-metis)        WITH_METIS=false; shift ;;
        --no-wps)          WITH_WPS=false; shift ;;
        --no-post-tools)   WITH_POST_TOOLS=false; shift ;;
        --wps-version)
            take_value "$@" || die "--wps-version requires a version argument"
            WPS_VER_CLI="$2"; shift 2 ;;
        --convert-mpas-ref)
            take_value "$@" || die "--convert-mpas-ref requires an argument"
            CONVERT_MPAS_REF_CLI="$2"; shift 2 ;;
        --geog)           WITH_GEOG=true; shift ;;
        --geog-dir)
            take_value "$@" || die "--geog-dir requires a directory argument"
            GEOG_DIR_CLI="$2"; shift 2 ;;
        --jedi)           WITH_JEDI=true; shift ;;
        --with-esmf)      WITH_ESMF=true; shift ;;
        --bundle-tag)
            take_value "$@" || die "--bundle-tag requires a tag argument"
            BUNDLE_TAG_CLI="$2"; shift 2 ;;
        --install)
            if take_value "$@"; then INSTALL_ARG="$2"; shift 2
            else INSTALL_ARG="current"; shift; fi ;;
        --update)
            if take_value "$@"; then UPDATE_ARG="$2"; shift 2
            else UPDATE_ARG="current"; shift; fi ;;
        --list)          LIST_MODE="list"; shift ;;
        --listall)       LIST_MODE="listall"; shift ;;
        --continue)       CONTINUE=true; shift ;;
        --repodir)
            take_value "$@" || die "--repodir requires a directory argument"
            REPO_DIR="$2"; shift 2 ;;
        --import)
            take_value "$@" || die "--import requires the path of an existing MPAS run directory"
            IMPORT_DIRS+=("$2"); shift 2 ;;
        --nolocal)        NOLOCAL=true; shift ;;
        --nounpack)       DOWNLOAD_ONLY=true; shift ;;
        --savepkgs)       SAVEPKGS=true; shift ;;
        --proxy)
            take_value "$@" || die "--proxy requires an argument, e.g. --proxy 192.168.1.10:3128 or --proxy user:pass@host:3128"
            PROXY_ARG="$2"; shift 2 ;;
        --curl)          FORCE_CURL=true; shift ;;
        --wget)          FORCE_WGET=true; shift ;;
        --allyes)        ALLYES=true; shift ;;
        --debug)         DEBUG=true; shift ;;
        --scour)         SCOUR=true; shift ;;
        --norefresh)     NOREFRESH=true; shift ;;
        --download-only)  DOWNLOAD_ONLY=true; shift ;;
        --url-check)     URL_CHECK=true; shift ;;
        --force)         FORCE=true; shift ;;
        --version)       print_version ;;
        --flags)         print_flags ;;
        --status)         STATUS_MODE=true; shift ;;
        -h|--help)        usage ;;
        # ---- domains ----
        --mkdomain)
            take_value "$@" || die "--mkdomain requires a name (letters, digits, dot, dash, underscore)"
            MKDOMAIN_ARG="$2"; shift 2 ;;
        --mesh)
            take_value "$@" || die "--mesh requires a mesh name (e.g. x1.40962) or 'list'"
            MESH_ARG="$2"; shift 2 ;;
        --mesh-dir)
            take_value "$@" || die "--mesh-dir requires a directory argument"
            MESH_DIR_ARG="$2"; shift 2 ;;
        --domain)
            take_value "$@" || die "--domain requires a name or path"
            DOMAIN_ARG="$2"; shift 2 ;;
        # ---- data / run ----
        --getdata)
            if take_value "$@"; then GETDATA_ARG="$2"; shift 2
            else GETDATA_ARG="gfs"; shift; fi ;;
        --date)
            take_value "$@" || die "--date requires YYYYMMDD"
            IC_DATE="$2"; shift 2 ;;
        --cycle)
            take_value "$@" || die "--cycle requires 00|06|12|18"
            IC_CYCLE="$2"; shift 2 ;;
        --start)
            take_value "$@" || die "--start requires an integer forecast hour"
            IC_START="$2"; shift 2 ;;
        --end)
            take_value "$@" || die "--end requires an integer forecast hour"
            IC_END="$2"; shift 2 ;;
        --step)
            take_value "$@" || die "--step requires an integer number of hours"
            IC_STEP="$2"; shift 2 ;;
        --hours)
            take_value "$@" || die "--hours requires an integer number of hours"
            IC_HOURS="$2"; shift 2 ;;
        --margin)
            take_value "$@" || die "--margin requires a number of degrees"
            GFS_MARGIN="$2"; shift 2 ;;
        --bbox)
            # --bbox W E S N : exactly four numeric tokens must follow
            [ $# -ge 5 ] || die "--bbox requires four numbers: W E S N"
            BBOX_ARG="$2 $3 $4 $5"; shift 5 ;;
        --full)          GFS_FULL=true; shift ;;
        --subset)        GFS_FULL=false; shift ;;
        --run)
            # collect up to four following non-dash tokens:
            #   --run auto | --run YYYYMMDD CC HH | optional trailing 'gfs'
            shift
            n=0
            while [ $# -gt 0 ] && [ "${1#-}" = "$1" ] && [ "$n" -lt 4 ]; do
                RUN_ARGS="$RUN_ARGS $1"
                n=$((n+1)); shift
            done
            RUN_ARGS="${RUN_ARGS# }" ;;
        --np)
            take_value "$@" || die "--np requires a positive integer"
            NP_ARG="$2"; shift 2 ;;
        --dt)
            take_value "$@" || die "--dt requires the timestep in seconds"
            DT_ARG="$2"; shift 2 ;;
        --vert-levels)
            take_value "$@" || die "--vert-levels requires an integer"
            VERT_LEVELS="$2"; shift 2 ;;
        --out-interval)
            take_value "$@" || die "--out-interval requires hours"
            OUT_INTERVAL="$2"; shift 2 ;;
        --lbc-interval)
            take_value "$@" || die "--lbc-interval requires hours"
            LBC_INTERVAL="$2"; shift 2 ;;
        --suite)
            take_value "$@" || die "--suite requires 'mesoscale_reference' or 'convection_permitting'"
            SUITE_ARG="$2"; shift 2 ;;
        --spechumd)      SPECHUMD=true; shift ;;
        --fg-levels)
            take_value "$@" || die "--fg-levels requires an integer"
            FG_LEVELS_ARG="$2"; shift 2 ;;
        --vtable)
            take_value "$@" || die "--vtable requires a Vtable file path"
            VTABLE_ARG="$2"; shift 2 ;;
        --met-prefix)
            take_value "$@" || die "--met-prefix requires a prefix string"
            MET_PREFIX="$2"; shift 2 ;;
        --sst-update)    SST_UPDATE=true; shift ;;
        --sst-dir)
            take_value "$@" || die "--sst-dir requires a directory argument"
            SST_DIR_ARG="$2"; shift 2 ;;
        --sst-interval)
            take_value "$@" || die "--sst-interval requires seconds"
            SST_INTERVAL="$2"; shift 2 ;;
        # ---- post ----
        --post)
            if take_value "$@"; then POST_ARG="$2"; shift 2
            else POST_ARG="diag"; shift; fi ;;
        --res)
            take_value "$@" || die "--res requires a resolution in degrees"
            POST_RES="$2"; shift 2 ;;
        --fields)
            take_value "$@" || die "--fields requires a file path"
            POST_FIELDS="$2"; shift 2 ;;
        --no-plot)       POST_PLOT=false; shift ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done

# normalize prefix to an absolute path (default $HOME/mpas is already absolute)
case "$PREFIX" in
    /*) ;;
    *)  PREFIX="$PWD/$PREFIX" ;;
esac

case "$JOBS" in
    ''|*[!0-9]*) die "--jobs / JOBS must be a positive integer (got: '$JOBS')" ;;
esac

# a leading 'v' in a requested version is tolerated (tags are v-prefixed)
[ -n "$MPAS_VER_CLI" ] && MPAS_VERSION="${MPAS_VER_CLI#[vV]}"
[ -n "$BUNDLE_TAG_CLI" ] && BUNDLE_VERSION="$BUNDLE_TAG_CLI"
[ -n "$WPS_VER_CLI" ] && WPS_VERSION="${WPS_VER_CLI#[vV]}"
[ -n "$CONVERT_MPAS_REF_CLI" ] && CONVERT_MPAS_REF="$CONVERT_MPAS_REF_CLI"

if [ "$WITH_ESMF" = true ] && [ "$WITH_JEDI" = false ]; then
    die "--with-esmf only makes sense together with --jedi"
fi

case "$PRECISION" in
    single|double) ;;
    *) die "--precision must be 'single' or 'double' (Guide Sec. 3.4)" ;;
esac

if [ "$FORCE_CURL" = true ] && [ "$FORCE_WGET" = true ]; then
    die "--curl and --wget are mutually exclusive"
fi

if [ -n "$INSTALL_ARG" ] && [ -n "$UPDATE_ARG" ]; then
    die "--install and --update are mutually exclusive (choose one)"
fi

case "$IC_CYCLE" in
    00|06|12|18) ;;
    *) die "--cycle must be 00, 06, 12 or 18" ;;
esac

case "$IC_DATE" in
    '') ;;
    [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
    *) die "--date must be YYYYMMDD (8 digits)" ;;
esac

case "$IC_STEP" in ''|*[!0-9]*) die "--step must be a positive integer" ;; esac
case "$IC_START" in ''|*[!0-9]*) die "--start must be a non-negative integer" ;; esac
case "$IC_END" in ''|*[!0-9]*) die "--end must be a non-negative integer" ;; esac
if [ "$IC_END" -lt "$IC_START" ]; then
    die "--end ($IC_END) must not be smaller than --start ($IC_START)"
fi

if [ -n "$SUITE_ARG" ]; then
    case "$SUITE_ARG" in
        mesoscale_reference|convection_permitting) ;;
        *) die "--suite must be 'mesoscale_reference' or 'convection_permitting'" ;;
    esac
fi

if [ -n "$NP_ARG" ]; then
    case "$NP_ARG" in ''|*[!0-9]*) die "--np must be a positive integer" ;; esac
    [ "$NP_ARG" -gt 0 ] || die "--np must be a positive integer"
fi

case "$POST_ARG" in
    ''|all|diag|history) ;;
    *) die "--post accepts: all, diag or history" ;;
esac

# ---- MPAS release selection (--install / --update) ---------------------
if [ -n "$INSTALL_ARG" ]; then
    case "$INSTALL_ARG" in
        list|listall) LIST_MODE="$INSTALL_ARG" ;;
        current)      INSTALL_MODE=true; MPAS_VERSION=$(resolve_latest_release) ;;
        *)            INSTALL_MODE=true; MPAS_VERSION="${INSTALL_ARG#[vV]}" ;;
    esac
fi
if [ -n "$UPDATE_ARG" ]; then
    case "$UPDATE_ARG" in
        list|listall) LIST_MODE="$UPDATE_ARG" ;;
        current)      UPDATE_MODE=true; MPAS_VERSION=$(resolve_latest_release) ;;
        *)            UPDATE_MODE=true; MPAS_VERSION="${UPDATE_ARG#[vV]}" ;;
    esac
fi

if [ -n "$LIST_MODE" ]; then
    list_releases "$LIST_MODE"
    exit 0
fi

# refuse "fantasy releases" when the release was picked with --install/--update
# (MPAS behavior); --mpas-version keeps building whatever tag is requested.
if [ "$INSTALL_MODE" = true ] || [ "$UPDATE_MODE" = true ]; then
    if ! release_exists "$MPAS_VERSION"; then
        die "Fantasy Release: v$MPAS_VERSION - that is not an available MPAS-Model release. Use --list to see the available releases, or --mpas-version <tag> to build a specific tag without release checking."
    fi
fi

# ---- proxy (MPAS --proxy) -----------------------------------------------------
if [ -n "$PROXY_ARG" ]; then
    case "$PROXY_ARG" in
        http://*|https://*) PROXY_URL="$PROXY_ARG" ;;
        *)                  PROXY_URL="http://$PROXY_ARG" ;;
    esac
    export http_proxy="$PROXY_URL" https_proxy="$PROXY_URL"
    export HTTP_PROXY="$PROXY_URL" HTTPS_PROXY="$PROXY_URL"
    log "proxy              : $PROXY_URL"
fi

# ---- debug mode: trace everything that follows (MPAS --debug) -----------------
if [ "$DEBUG" = true ]; then
    PS4='+ [install_mpas ${BASH_SOURCE##*/}:${LINENO}] '
    set -x
fi

#--------------------------- URL check mode -----------------------------------
if [ "$URL_CHECK" = true ]; then
    check_url() {
        local name="$1" url="$2" code
        if command -v curl >/dev/null 2>&1; then
            code=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 30 "$url" 2>/dev/null || echo ERR)
        else
            code=$(wget --spider -S -T 30 "$url" 2>&1 | awk '/HTTP\//{print $2; exit}' || echo ERR)
        fi
        if [ "$code" = "200" ] || [ "$code" = "302" ]; then
            log "OK   [$name] $url"
        else
            warn "FAIL [$name] ($code) $url"
            return 1
        fi
    }
    check_git_ref() {
        # check_git_ref <name> <repo-url> <ref>  -- verifies a tag/branch exists
        local name="$1" repo="$2" ref="$3"
        if ! command -v git >/dev/null 2>&1; then
            warn "SKIP [$name] git not available to check $repo"
            return 0
        fi
        if git ls-remote --exit-code "$repo" "$ref" >/dev/null 2>&1; then
            log "OK   [$name] $repo ($ref)"
        else
            warn "FAIL [$name] $repo ($ref not found)"
            return 1
        fi
    }
    log "checking all download URLs ..."
    n_ok=0; n_fail=0
    # a recent-but-real GFS cycle for the data URLs (yesterday 00Z UTC)
    gfs_probe_date=$(date -u -d "yesterday" +%Y%m%d 2>/dev/null || echo "")
    for entry in \
        "mpich|${MPICH_URLS[0]}" \
        "zlib|${ZLIB_URLS[0]}" \
        "hdf5|${HDF5_URLS[0]}" \
        "netcdf-c|${NETCDF_C_URLS[0]}" \
        "netcdf-fortran|${NETCDF_F_URLS[0]}" \
        "pnetcdf|${PNETCDF_URLS[0]}" \
        "pio|${PIO_URLS[0]}" \
        "metis|${METIS_URLS[0]}" \
        "metis-mirror|${METIS_URLS[1]}" \
        "wps|${WPS_URLS[0]}" \
        "convert_mpas|${CONVERT_MPAS_URLS[0]}" \
        "geog|${GEOG_URLS[0]}" \
        "mesh-x1.40962|${MPAS_MESH_BASE}/x1.40962.tar.gz" \
        "mesh-x1.40962-static|${MPAS_MESH_BASE}/x1.40962_static.tar.gz" \
        "mesh-x4.163842|${MPAS_MESH_BASE}/x4.163842.tar.gz" \
        "mpas|https://github.com/MPAS-Dev/MPAS-Model/archive/refs/tags/v${MPAS_VERSION}.tar.gz" \
        "mpas-data|${MPAS_DATA_URLS[0]}" \
        "gfs-aws-yesterday|${GFS_AWS_BASE}.${gfs_probe_date:-20260101}/00/atmos/gfs.t00z.pgrb2.0p25.f000" ; do
        if check_url "${entry%%|*}" "${entry#*|}"; then n_ok=$((n_ok+1)); else n_fail=$((n_fail+1)); fi
    done
    if [ "$WITH_GEOG" = false ] && [ -z "$GEOG_DIR_CLI" ]; then
        log "note: the geog URL is verified above for completeness, but it is only"
        log "      downloaded when --geog is given (static-file generation)"
    fi
    if [ "$WITH_JEDI" = true ]; then
        for entry in \
            "ecbuild|${ECBUILD_URLS[0]}" \
            "expat|${EXPAT_URLS[0]}" \
            "udunits|${UDUNITS_URLS[0]}" \
            "udunits-mirror|${UDUNITS_URLS[1]}" \
            "gsl-lite|${GSL_LITE_URLS[0]}" \
            "eigen|${EIGEN_URLS[0]}" \
            "netcdf-cxx4|${NETCDF_CXX_URLS[0]}" \
            "lapack|${LAPACK_URLS[0]}" \
            "boost|${BOOST_URLS[0]}" \
            "boost-mirror|${BOOST_URLS[1]}" \
            "esmf|${ESMF_URLS[0]}"; do
            if check_url "${entry%%|*}" "${entry#*|}"; then n_ok=$((n_ok+1)); else n_fail=$((n_fail+1)); fi
        done
        # git-based sources: verify the exact tag exists
        if check_git_ref "mpas-bundle" "$MPAS_BUNDLE_GIT" "refs/tags/$BUNDLE_VERSION"; then
            n_ok=$((n_ok+1))
        else
            n_fail=$((n_fail+1))
        fi
    fi
    if check_git_ref "convert_mpas-ref" "https://github.com/mgduda/convert_mpas.git" "refs/heads/${CONVERT_MPAS_REF}"; then
        n_ok=$((n_ok+1))
    else
        n_fail=$((n_fail+1))
    fi
    log "URL check complete: $n_ok OK, $n_fail failed"
    log "note: NOMADS ($GFS_NOMADS_FILTER) is checked at download time, not here"
    [ "$n_fail" -eq 0 ] || exit 1
    exit 0
fi

#--------------------------- preflight ----------------------------------------
stage_preflight() {
    CURRENT_STAGE="preflight"

    # mkdir may need two levels; do it verbosely but safely
    mkdir -p "$PREFIX"
    if [ ! -w "$PREFIX" ]; then
        die "prefix $PREFIX is not writable by $USER"
    fi
    STAMP_DIR="$PREFIX/.stamps"
    SRC_DIR="$PREFIX/src"
    TARBALL_DIR="$SRC_DIR/tarballs"
    LOG_DIR="$SRC_DIR/logs"
    MESH_DIR="$PREFIX/meshes"
    DOMAINS_DIR="$PREFIX/domains"
    mkdir -p "$STAMP_DIR" "$SRC_DIR" "$TARBALL_DIR" "$LOG_DIR" "$MESH_DIR" "$DOMAINS_DIR"

    # WPS / convert_mpas source locations
    WPS_SRC="$SRC_DIR/WPS-${WPS_VERSION}"
    MPAS_SRC="$SRC_DIR/MPAS-Model-${MPAS_VERSION}"

    # GEOG data directory (--geog downloads into $PREFIX/geog)
    if [ -n "$GEOG_DIR_CLI" ]; then
        [ -d "$GEOG_DIR_CLI" ] || die "--geog-dir: directory not found: $GEOG_DIR_CLI"
        GEOG_DATA_DIR=$(cd "$GEOG_DIR_CLI" && pwd)
    elif [ "$WITH_GEOG" = true ]; then
        GEOG_DATA_DIR="$PREFIX/geog"
    elif [ -d "$PREFIX/geog" ]; then
        GEOG_DATA_DIR="$PREFIX/geog"
    else
        GEOG_DATA_DIR=""
    fi

    # MPAS release state: which release is installed here?
    STATE_FILE="$PREFIX/.mpas-release"
    INSTALLED_RELEASE=""
    if [ -f "$STATE_FILE" ]; then
        INSTALLED_RELEASE=$(head -n 1 "$STATE_FILE" | tr -d '[:space:]')
    fi

    # MPAS --repodir: a local package repository takes precedence over mirrors
    if [ -n "$REPO_DIR" ]; then
        [ -d "$REPO_DIR" ] || die "--repodir: directory not found: $REPO_DIR"
        REPO_DIR=$(cd "$REPO_DIR" && pwd)
        log "local repository  : $REPO_DIR"
    fi

    # downloader (needed even for --download-only); --curl/--wget override
    if [ "$FORCE_CURL" = true ]; then
        command -v curl >/dev/null 2>&1 || die "--curl requested but curl is not installed"
        FETCHER=curl
    elif [ "$FORCE_WGET" = true ]; then
        command -v wget >/dev/null 2>&1 || die "--wget requested but wget is not installed"
        FETCHER=wget
    elif command -v curl >/dev/null 2>&1; then
        FETCHER=curl
    elif command -v wget >/dev/null 2>&1; then
        FETCHER=wget
    else
        die "need either curl or wget to download sources"
    fi

    # parallel jobs
    if [ "$JOBS" -le 0 ]; then
        if command -v nproc >/dev/null 2>&1; then
            JOBS=$(nproc)
        else
            JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
        fi
        [ "$JOBS" -gt 16 ] && JOBS=16          # be kind to memory on big nodes
    fi

    log "prefix            : $PREFIX"
    log "parallel jobs     : $JOBS"
    log "downloader        : $FETCHER"
    log "MPAS version      : $MPAS_VERSION"
    log "MPAS precision    : $PRECISION"
    log "build METIS       : $WITH_METIS"
    log "build WPS/ungrib  : $WITH_WPS"
    log "post-processing   : $([ "$WITH_POST_TOOLS" = true ] && echo 'convert_mpas + quick-look' || echo 'skipped (--no-post-tools)')"
    if [ -n "$GEOG_DATA_DIR" ]; then
        log "WPS_GEOG data     : $GEOG_DATA_DIR"
    else
        log "WPS_GEOG data     : none (pass --geog to enable static-file generation)"
    fi
    if [ "$WITH_JEDI" = true ]; then
        command -v git >/dev/null 2>&1 \
            || die "git is required for --jedi (the MPAS-JEDI bundle and its JEDI components are fetched from GitHub)"
        ESMF_NOTE="no"
        [ "$WITH_ESMF" = true ] && ESMF_NOTE="yes"
        log "build MPAS-JEDI  : yes (mpas-bundle $BUNDLE_VERSION, ESMF: $ESMF_NOTE)"
    else
        log "build MPAS-JEDI  : no (pass --jedi to also build the data-assimilation system)"
    fi
    if [ -n "$INSTALLED_RELEASE" ]; then
        log "installed release : v$INSTALLED_RELEASE  (state: $STATE_FILE)"
    else
        log "installed release : none (fresh installation)"
    fi

    # rough disk budget (MPAS prints per-package space needs; we warn early)
    if command -v df >/dev/null 2>&1; then
        avail_kb=$(df -P "$PREFIX" 2>/dev/null | awk 'NR==2{print $4}' || echo "")
        case "$avail_kb" in ''|*[!0-9]*) avail_kb="" ;; esac
        if [ -n "$avail_kb" ]; then
            need_gb=5
            [ "$WITH_JEDI" = true ] && need_gb=15
            if [ "$avail_kb" -lt $((need_gb * 1024 * 1024)) ]; then
                warn "only ~$((avail_kb/1024/1024)) GB free under $PREFIX; this install needs roughly $need_gb GB (tarballs + build trees)"
            fi
            if [ "$WITH_GEOG" = true ] && [ "$avail_kb" -lt $((35 * 1024 * 1024)) ]; then
                warn "only ~$((avail_kb/1024/1024)) GB free; --geog needs roughly 30+ GB once unpacked"
            fi
        fi
    fi

    # MPAS --debug: dump the effective configuration
    if [ "$DEBUG" = true ]; then
        log "debug config dump :"
        log "  INSTALL_MODE=$INSTALL_MODE UPDATE_MODE=$UPDATE_MODE CONTINUE=$CONTINUE SCOUR=$SCOUR NOREFRESH=$NOREFRESH"
        log "  NOLOCAL=$NOLOCAL SAVEPKGS=$SAVEPKGS FORCE=$FORCE ALLYES=$ALLYES"
        log "  REPO_DIR=$REPO_DIR IMPORTS=${IMPORT_DIRS[*]:-} PROXY_ARG=$PROXY_ARG"
        log "  WITH_JEDI=$WITH_JEDI WITH_ESMF=$WITH_ESMF BUNDLE_VERSION=$BUNDLE_VERSION"
        log "  WITH_WPS=$WITH_WPS WPS_VERSION=$WPS_VERSION WITH_POST_TOOLS=$WITH_POST_TOOLS"
        log "  WITH_GEOG=$WITH_GEOG GEOG_DATA_DIR=$GEOG_DATA_DIR"
        log "  MESH_ARG=$MESH_ARG MKDOMAIN_ARG=$MKDOMAIN_ARG DOMAIN_ARG=$DOMAIN_ARG"
        log "  GETDATA_ARG=$GETDATA_ARG RUN_ARGS='$RUN_ARGS' POST_ARG=$POST_ARG"
        log "  TARBALL_DIR=$TARBALL_DIR STAMP_DIR=$STAMP_DIR"
    fi

    # keep the ./mpas domain helpers in sync with this (possibly updated) script
    install_self_copy || true
}

#--------------------------- build toolchain check -----------------------------
# Called only when actually building (not in --download-only mode).
die_missing_tool() {
    # die_missing_tool <cmd> <apt-packages> <conda-packages> [reason]
    # Prints both fix paths: clusters and laptops often lack root, and an
    # active conda base env can provide the toolchain without any sudo.
    local cmd="$1" apt_pkgs="$2" conda_pkgs="$3" why="${4:-}"
    die "required tool '$cmd' not found in PATH${why:+ - $why}
   fix (with sudo):      sudo apt-get install $apt_pkgs
   fix (conda, no sudo): conda install -y -c conda-forge $conda_pkgs"
}

check_build_tools() {
    CURRENT_STAGE="build-tools"

    for cmd in gcc gfortran make tar; do
        command -v "$cmd" >/dev/null 2>&1 || die_missing_tool "$cmd" "build-essential gfortran" "gcc gfortran make"
    done
    command -v cmake >/dev/null 2>&1 || die_missing_tool "cmake" "cmake" "cmake" "required to build PIO 2.x"
    if [ "$WITH_METIS" = true ]; then
        command -v xz >/dev/null 2>&1 || die_missing_tool "xz" "xz-utils" "xz" "required to unpack METIS"
    fi
    if [ "$WITH_WPS" = true ]; then
        command -v perl >/dev/null 2>&1 \
            || die_missing_tool "perl" "perl" "perl" "required to configure WPS (ungrib)"
    fi

    # toolchain sanity (informational)
    gfortran_major=$( (gfortran -dumpversion 2>/dev/null || echo 0) | cut -d. -f1 )
    case "$gfortran_major" in
        ''|*[!0-9]*) gfortran_major=0 ;;
    esac
    if [ "$gfortran_major" -lt 9 ]; then
        warn "gfortran major version '$gfortran_major' is old; MPAS-Atmosphere 8.x is best built with gfortran >= 9"
    fi
    cmake_major=$( (cmake --version 2>/dev/null | awk 'NR==1{gsub(/[^0-9.]/,"",$3); split($3,a,"."); print a[1]*100+a[2]}') || echo 0 )
    [ "$cmake_major" -lt 310 ] && warn "cmake may be too old for PIO 2.x (need >= 3.10)"

    if [ "$WITH_JEDI" = true ]; then
        command -v git >/dev/null 2>&1 || die "git not found (required to clone the MPAS-JEDI bundle)"
        if [ "$cmake_major" -lt 323 ]; then
            die "cmake >= 3.23 is required for the MPAS-JEDI bundle (oops 1.13.0 needs it); found: $(cmake --version 2>/dev/null | head -1 || echo 'unknown')"
        fi
        if ! command -v python3 >/dev/null 2>&1; then
            warn "python3 not found; the JEDI build works without it, but ioda python tools will be unavailable"
        fi
        if ! command -v git-lfs >/dev/null 2>&1; then
            warn "git-lfs not found; JEDI test-data repositories will contain pointer files only (fine while tests are disabled)"
        fi
        if [ "$gfortran_major" -lt 10 ]; then
            warn "gfortran major version '$gfortran_major'; the JEDI 2026.1 components build best with gcc/gfortran >= 10"
        fi
        log "MPAS-JEDI bundle  : $BUNDLE_VERSION"
    fi

    log "C toolchain       : $(gcc -dumpversion 2>/dev/null || echo '?')"
    log "Fortran toolchain : gfortran $gfortran_major"
    log "cmake             : $cmake_major"
}

#--------------------------- generic helpers ----------------------------------
tarball_ok() {
    # tarball_ok <file>  -- cheap completeness probe for a cached tarball.
    # A truncated/interrupted download fails the stream-integrity test and is
    # re-fetched instead of silently poisoning a later unpack stage.
    # Returns 0 when the format is unknown or the tester is unavailable.
    local f="$1"
    case "$f" in
        *.gz|*.tgz)
            command -v gzip >/dev/null 2>&1 || return 0
            gzip -t "$f" 2>/dev/null ;;
        *.xz)
            command -v xz >/dev/null 2>&1 || return 0
            xz -t "$f" 2>/dev/null ;;
        *.bz2)
            command -v bzip2 >/dev/null 2>&1 || return 0
            bzip2 -t "$f" 2>/dev/null ;;
        *) return 0 ;;
    esac
}

fetch_one() {
    # fetch_one <url> <output-file>   (returns non-zero on failure)
    local url="$1" out="$2"
    mkdir -p "$(dirname "$out")"
    if [ -s "$out" ]; then
        if [ "$NOLOCAL" = true ]; then
            #MPAS --nolocal: fetch the files again, ignoring the local copy
            log "  --nolocal: discarding cached $(basename "$out")"
            rm -f "$out"
        elif tarball_ok "$out"; then
            log "  cached: $(basename "$out")"
            return 0
        else
            warn "  cached $(basename "$out") failed the integrity test (truncated download?) - re-downloading"
            rm -f "$out"
        fi
    fi
    log "  downloading $(basename "$out")"
    log "           from $url"
    local rc=0
    case "$FETCHER" in
        curl) curl -fsSL --connect-timeout 30 --retry 4 --retry-delay 5 --max-time 1800 -o "$out" "$url" || rc=$? ;;
        wget) wget -q -T 30 -t 4 -O "$out" "$url" || rc=$? ;;
    esac
    if [ "$rc" -ne 0 ]; then
        # never leave a partial file behind: it would be picked up as a
        # "cached" tarball by the next run and break the unpack stage
        rm -f "$out"
        return 1
    fi
    return 0
}

fetch_any() {
    # fetch_any <output-file> <url1> [url2] ...  -- first source that works wins:
    #   1. the local repository (--repodir )
    #   2. the cached copy in $TARBALL_DIR (unless --nolocal)
    #   3. the remote mirrors in order
    local out="$1"; shift
    local fname; fname=$(basename "$out")
    if [ -s "$out" ]; then
        if [ "$NOLOCAL" = true ]; then
            log "  --nolocal: discarding cached $fname"
            rm -f "$out"
        elif tarball_ok "$out"; then
            log "  cached: $fname"
            return 0
        else
            warn "  cached $fname failed the integrity test (truncated download?) - re-downloading"
            rm -f "$out"
        fi
    fi
    if [ -n "$REPO_DIR" ] && [ -f "$REPO_DIR/$fname" ]; then
        log "  local repository: $REPO_DIR/$fname"
        cp -f "$REPO_DIR/$fname" "$out" || die "could not copy $fname from the local repository $REPO_DIR"
        return 0
    fi
    if [ -n "$REPO_DIR" ]; then
        warn "  $fname not found in the local repository $REPO_DIR - falling back to the remote mirrors"
    fi
    local url
    for url in "$@"; do
        if fetch_one "$url" "$out"; then
            [ -s "$out" ] && return 0
        fi
        warn "  source failed or empty, trying next mirror ..."
    done
    die "could not download $fname from any source"
}

unpack() {
    # unpack <tarball> <dest-parent-dir>
    local tb="$1" dest="$2"
    mkdir -p "$dest"
    case "$tb" in
        *.tar.gz|*.tgz) tar -xzf "$tb" -C "$dest" ;;
        *.tar.xz)       tar -xJf "$tb" -C "$dest" ;;
        *.tar.bz2)      tar -xjf "$tb" -C "$dest" ;;
        *.tar)          tar -xf "$tb" -C "$dest" ;;
        *) die "unknown tarball format: $tb" ;;
    esac
}

run_stage() {
    # run_stage <name> <stamp-file> <function> [args...]
    local name="$1" stamp="$2"; shift 2
    if [ -f "$stamp" ] && [ "$FORCE" = false ]; then
        log "[$name] already installed - skipping (use --force to rebuild)"
        return 0
    fi
    CURRENT_STAGE="$name"
    log "[$name] ==================== building ===================="
    "$@"
    mkdir -p "$(dirname "$stamp")"
    date '+%Y-%m-%d %H:%M:%S' > "$stamp"
    log "[$name] ==================== done ========================"
}

#--------------------------- MPAS install state --------------------------
install_complete() {
    # true when every build stamp for the requested release/precision/options
    # is present. MPAS-dependent stamps carry the release (and precision) so
    # that --update to a new release rebuilds exactly those stages while the
    # version-independent libraries stay stamped .
    [ -f "$STAMP_DIR/mpas-source-${MPAS_VERSION}.done" ] || return 1
    [ -f "$STAMP_DIR/mpas-cores-${MPAS_VERSION}-${PRECISION}.done" ] || return 1
    [ -f "$STAMP_DIR/rundir-${MPAS_VERSION}.done" ] || return 1
    if [ "$WITH_JEDI" = true ] && [ ! -f "$STAMP_DIR/jedi-mpas-jedi-${BUNDLE_VERSION}-${PRECISION}.done" ]; then
        return 1
    fi
    return 0
}

check_installed_state() {
    # MPAS release bookkeeping: refuse redundant installs and downgrades
    # unless --force is passed (mirrors MPAS_SystemInstall / MPAS_SystemUpdate).
    # The installed release itself was already logged by stage_preflight.
    [ "$DOWNLOAD_ONLY" = true ] && return 0
    if [ "$UPDATE_MODE" = true ] && [ -z "$INSTALLED_RELEASE" ]; then
        warn "--update requested but no previous installation was found; performing a full install of v$MPAS_VERSION instead"
    fi
    if [ -n "$INSTALLED_RELEASE" ] && release_lt "$MPAS_VERSION" "$INSTALLED_RELEASE" && [ "$FORCE" = false ]; then
        echo
        warn "Installation Faux Paux: v$INSTALLED_RELEASE > v$MPAS_VERSION"
        die "you are attempting to install an earlier release than the one currently installed (v$INSTALLED_RELEASE). If you are true about your intent, re-run with --force."
    fi
    if [ "$MPAS_VERSION" = "$INSTALLED_RELEASE" ]; then
        if install_complete; then
            if [ "$FORCE" = true ]; then
                log "v$MPAS_VERSION is already fully installed - --force given, rebuilding it"
                return 0
            fi
            if [ "$UPDATE_MODE" = true ]; then
                log "No need to update - you are current (v$INSTALLED_RELEASE)!"
                exit 0
            fi
            if [ "$CONTINUE" = true ]; then
                log "v$MPAS_VERSION is already fully installed - nothing to do (--continue)"
                exit 0
            fi
            echo
            log "MPAS-Atmosphere v$MPAS_VERSION ($PRECISION precision) is already fully installed under $PREFIX."
            log "   --force      re-install this release (reuses local tarballs when present)"
            log "   --nolocal    re-install after re-downloading every package"
            log "   --update     move to the newest available release"
            log "   --list       show the available releases"
            log "   --mkdomain NAME --mesh MESH   create a simulation domain"
            log "   --status     report the installation, meshes and domains"
            exit 0
        fi
        log "resuming the partial installation of v$MPAS_VERSION from the existing build stamps"
    fi
}

confirm_plan() {
    # MPAS "Is this OK by you?" prompt before anything is downloaded;
    # skipped with --allyes or in non-interactive sessions
    local METIS_NOTE="yes" JEDI_NOTE="no" IMPORT_NOTE="none"
    local WPS_NOTE="no" POST_NOTE="no" GEOG_NOTE="none"
    [ "$WITH_METIS" = false ] && METIS_NOTE="no"
    [ "$WITH_JEDI" = true ] && JEDI_NOTE="yes (mpas-bundle $BUNDLE_VERSION)"
    [ -n "${IMPORT_DIRS[*]:-}" ] && IMPORT_NOTE="${IMPORT_DIRS[*]}"
    [ "$WITH_WPS" = true ] && WPS_NOTE="yes (ungrib)"
    [ "$WITH_POST_TOOLS" = true ] && POST_NOTE="yes (convert_mpas + quick-look)"
    [ -n "$GEOG_DATA_DIR" ] && GEOG_NOTE="$GEOG_DATA_DIR"
    local SPACE_NOTE="~5 GB" TIME_NOTE="30-90 minutes"
    [ "$WITH_JEDI" = true ] && SPACE_NOTE="~15 GB" && TIME_NOTE="2-4 hours"
    echo
    log "------------------------------------------------------------------------------"
    log "release to install : v$MPAS_VERSION ($PRECISION precision)"
    log "prefix             : $PREFIX"
    log "optional components: METIS=$METIS_NOTE  WPS=$WPS_NOTE  post-tools=$POST_NOTE"
    log "MPAS-JEDI          : $JEDI_NOTE  ESMF=$WITH_ESMF  GEOG=$GEOG_NOTE"
    log "import run dirs    : $IMPORT_NOTE"
    log "disk / time budget : $SPACE_NOTE, $TIME_NOTE"
    log "------------------------------------------------------------------------------"
    [ "$ALLYES" = true ] && return 0
    if [ -t 0 ]; then
        printf '%s[install_mpas]%s Installing MPAS-Atmosphere v%s as configured above. Is this OK by you? [OK by me]: ' \
            "$C_INFO" "$C_END" "$MPAS_VERSION"
        local ans=""
        read -r ans || ans=""
        case "$ans" in
            ""|[Yy]|[Yy][Ee][Ss]|[Oo][Kk]*) return 0 ;;
            *) log "Maybe we can try again later - Bye"; exit 0 ;;
        esac
    else
        log "non-interactive session detected - proceeding automatically (--allyes suppresses the prompt on terminals)"
    fi
}

retire_old_source() {
    # when moving to a different release, retire the previous MPAS source tree
    # (renamed to *.old, or deleted with --scour)
    [ -n "$INSTALLED_RELEASE" ] || return 0
    [ "$INSTALLED_RELEASE" != "$MPAS_VERSION" ] || return 0
    local old="$SRC_DIR/MPAS-Model-${INSTALLED_RELEASE}"
    [ -d "$old" ] || return 0
    if [ "$SCOUR" = true ]; then
        log "[update] --scour: deleting the previous release source tree $old"
        rm -rf "$old"
    else
        local retired="${old}.old"
        [ -e "$retired" ] && rm -rf "$retired"
        log "[update] retiring the previous release source tree -> $retired"
        log "[update] (delete it once the new release is verified, or pass --scour next time)"
        mv "$old" "$retired"
    fi
}

import_run_dirs() {
    # MPAS --import: bring existing MPAS run directories into this install
    if [ -z "${IMPORT_DIRS[*]:-}" ]; then
        return 0
    fi
    local d base dest
    for d in "${IMPORT_DIRS[@]}"; do
        [ -d "$d" ] || die "--import: directory not found: $d"
        if [ ! -f "$d/namelist.atmosphere" ] && [ ! -f "$d/streams.atmosphere" ]; then
            die "--import: $d does not look like an MPAS run directory (no namelist.atmosphere or streams.atmosphere found)"
        fi
        base=$(basename "$d")
        dest="$PREFIX/run/$base"
        [ -e "$dest" ] && die "--import: destination already exists: $dest"
        mkdir -p "$dest"
        cp -a "$d"/. "$dest"/
        log "[import] imported run directory '$base' into $dest"
        log "[import] note: executable symlinks inside an imported run dir may point at the old install - refresh them if needed"
    done
}

cleanup_tarballs() {
    # MPAS --savepkgs semantics: tarballs are removed after a fully successful
    # install unless --savepkgs was passed
    if [ "$SAVEPKGS" = true ]; then
        log "keeping the package tarballs in $TARBALL_DIR (--savepkgs)"
        return 0
    fi
    [ -d "$TARBALL_DIR" ] || return 0
    local size_kb
    size_kb=$(du -sk "$TARBALL_DIR" 2>/dev/null | awk '{print $1}')
    case "$size_kb" in ''|*[!0-9]*) size_kb=0 ;; esac
    rm -f "${TARBALL_DIR:?}"/*
    log "removed the cached tarballs (freed ~$((size_kb/1024)) MB) - pass --savepkgs to keep them next time"
}

write_state() {
    # record the installed release
    {
        echo "$MPAS_VERSION"
        echo "precision: $PRECISION"
        echo "jedi: $([ "$WITH_JEDI" = true ] && printf '%s' "$BUNDLE_VERSION" || printf 'none')"
        echo "metis: $WITH_METIS"
        echo "wps: $([ "$WITH_WPS" = true ] && printf '%s' "$WPS_VERSION" || printf 'none')"
        echo "geog: ${GEOG_DATA_DIR:-none}"
        echo "updated: $(date '+%Y-%m-%d %H:%M:%S')"
    } > "$STATE_FILE"
    log "recorded release state: $STATE_FILE"
}

#--------------------------- 1. MPICH ------------------------------------------
fetch_mpich()   { fetch_any "$TARBALL_DIR/mpich-${MPICH_VERSION}.tar.gz" "${MPICH_URLS[@]}"; }

build_mpich() {
    local LOG="$LOG_DIR/mpich.log"
    local tb="$TARBALL_DIR/mpich-${MPICH_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/mpich-${MPICH_VERSION}"
    log "[mpich] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export CC=gcc CXX=g++ FC=gfortran F77=gfortran
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "MPICH build failed" "$LOG"
    export PATH="$PREFIX/bin:$PATH"     # mpicc/mpifort used by later stages
}

#--------------------------- 2. zlib -------------------------------------------
fetch_zlib()    { fetch_any "$TARBALL_DIR/zlib-${ZLIB_VERSION}.tar.gz" "${ZLIB_URLS[@]}"; }

build_zlib() {
    local LOG="$LOG_DIR/zlib.log"
    local tb="$TARBALL_DIR/zlib-${ZLIB_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/zlib-${ZLIB_VERSION}"
    log "[zlib] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export CC=gcc
        export CPPFLAGS="-I$PREFIX/include"
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "zlib build failed" "$LOG"
}

#--------------------------- 3. HDF5 -------------------------------------------
fetch_hdf5()    { fetch_any "$TARBALL_DIR/hdf5-${HDF5_VERSION}.tar.gz" "${HDF5_URLS[@]}"; }

build_hdf5() {
    local LOG="$LOG_DIR/hdf5.log"
    local tb="$TARBALL_DIR/hdf5-${HDF5_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/hdf5-${HDF5_VERSION}"
    log "[hdf5] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc FC=mpifort
        export CPPFLAGS="-I$PREFIX/include"
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        # parallel HDF5: MPAS-JEDI (oops) requires a parallel netCDF
        ./configure --prefix="$PREFIX" --enable-fortran --enable-parallel
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "HDF5 build failed" "$LOG"
}

#--------------------------- 4. netCDF-C ---------------------------------------
fetch_netcdf_c() { fetch_any "$TARBALL_DIR/netcdf-c-${NETCDF_C_VERSION}.tar.gz" "${NETCDF_C_URLS[@]}"; }

build_netcdf_c() {
    local LOG="$LOG_DIR/netcdf-c.log"
    local tb="$TARBALL_DIR/netcdf-c-${NETCDF_C_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/netcdf-c-${NETCDF_C_VERSION}"
    log "[netcdf-c] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc
        export CPPFLAGS="-I$PREFIX/include"
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        # --disable-dap / --disable-byterange avoid a libcurl dependency that
        # is not needed for local MPAS model files.
        ./configure --prefix="$PREFIX" --enable-netcdf-4 --disable-dap --disable-byterange
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "netCDF-C build failed" "$LOG"
}

#--------------------------- 5. netCDF-Fortran ---------------------------------
fetch_netcdf_f() { fetch_any "$TARBALL_DIR/netcdf-fortran-${NETCDF_F_VERSION}.tar.gz" "${NETCDF_F_URLS[@]}"; }

build_netcdf_f() {
    local LOG="$LOG_DIR/netcdf-fortran.log"
    local tb="$TARBALL_DIR/netcdf-fortran-${NETCDF_F_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/netcdf-fortran-${NETCDF_F_VERSION}"
    log "[netcdf-fortran] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc FC=mpifort F77=mpifort
        export CPPFLAGS="-I$PREFIX/include"
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "netCDF-Fortran build failed" "$LOG"
}

#--------------------------- 6. PnetCDF ----------------------------------------
fetch_pnetcdf() { fetch_any "$TARBALL_DIR/pnetcdf-${PNETCDF_VERSION}.tar.gz" "${PNETCDF_URLS[@]}"; }

build_pnetcdf() {
    local LOG="$LOG_DIR/pnetcdf.log"
    local tb="$TARBALL_DIR/pnetcdf-${PNETCDF_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/pnetcdf-${PNETCDF_VERSION}"
    log "[pnetcdf] configure + compile with MPICH (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc CXX=mpicxx FC=mpifort F77=mpifort
        cd "$srcdir"
        # position-independent code: MPAS-JEDI links libpnetcdf.a into libsmiol.so
        ./configure --prefix="$PREFIX" --with-pic
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "PnetCDF build failed" "$LOG"
}

#--------------------------- 7. PIO 2.x ----------------------------------------
fetch_pio()     { fetch_any "$TARBALL_DIR/ParallelIO-${PIO_VERSION}.tar.gz" "${PIO_URLS[@]}"; }

build_pio() {
    local LOG="$LOG_DIR/pio.log"
    local tb="$TARBALL_DIR/ParallelIO-${PIO_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/ParallelIO-${PIO_VERSION}"
    log "[pio] cmake configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc FC=mpifort F77=mpifort F90=mpifort
        export NETCDF="$PREFIX" PNETCDF="$PREFIX"
        cd "$srcdir"
        rm -rf build && mkdir -p build && cd build
        cmake .. \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_PREFIX_PATH="$PREFIX" \
            -DNetCDF_ROOT="$PREFIX" \
            -DPnetCDF_ROOT="$PREFIX" \
            -DHDF5_ROOT="$PREFIX" \
            -DCMAKE_BUILD_TYPE=Release \
            -DPIO_ENABLE_TIMING=OFF \
            -DPIO_ENABLE_TESTS=OFF \
            -DPIO_ENABLE_EXAMPLES=OFF
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "PIO build failed" "$LOG"
}

#--------------------------- 8. METIS (optional) -------------------------------
fetch_metis()   { fetch_any "$TARBALL_DIR/metis-${METIS_VERSION}.tar.xz" "${METIS_URLS[@]}"; }

build_metis() {
    local LOG="$LOG_DIR/metis.log"
    local tb="$TARBALL_DIR/metis-${METIS_VERSION}.tar.xz"
    local srcdir="$SRC_DIR/metis-${METIS_VERSION}"
    log "[metis] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export CC=gcc
        cd "$srcdir"
        make config prefix="$PREFIX" cc=gcc
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "METIS build failed" "$LOG"
}

#--------------------------- 9. WPS (ungrib + rd_intermediate) ------------------
# Real-data initial conditions for MPAS are produced from WPS "intermediate"
# files, which in turn come from the ungrib program (MPAS-A Users Guide,
# "Running MPAS-Atmosphere"). We build only the pieces that are needed:
# ungrib.exe (GRIB2 -> intermediate) and rd_intermediate.exe (used to count
# the first-guess levels so that config_nfglevels can be set automatically).
# WPS bundles zlib/libpng/JasPer in external/ and installs them in grib2/
# when configure is run with --build-grib2-libs, so no extra packages are
# required. The csh "compile" script is replaced by direct make calls.
fetch_wps()     { fetch_any "$TARBALL_DIR/wps-${WPS_VERSION}.tar.gz" "${WPS_URLS[@]}"; }

build_wps() {
    local LOG="$LOG_DIR/wps.log"
    local tb="$TARBALL_DIR/wps-${WPS_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/WPS-${WPS_VERSION}"
    log "[wps] configure + ungrib build (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    command -v perl >/dev/null 2>&1 \
        || die "perl is required by the WPS configure step (apt-get install perl)"
    {
        # WPS configure needs the netCDF paths and perl; the platform menu is
        # answered automatically: prefer "Linux x86_64, gfortran (serial)"
        # (ungrib does not need MPI).
        export PATH="$PREFIX/bin:$PATH"
        export NETCDF="$PREFIX" NETCDFF="$PREFIX"
        cd "$srcdir"
        rm -f configure.wps
        local menu sel
        menu=$(printf '' | ./configure --nowrf --build-grib2-libs 2>&1 || true)
        printf '%s\n' "$menu" >> "$LOG"
        sel=$(printf '%s\n' "$menu" | awk -v arch="$(uname -m)" '
            $0 ~ "Linux .*" arch ", gfortran +\\(serial\\)" {print $1; exit}')
        if [ -z "$sel" ]; then
            sel=$(printf '%s\n' "$menu" | awk '/gfortran +\(serial\)/{print $1; exit}')
        fi
        if [ -z "$sel" ]; then
            echo "could not auto-select a WPS platform; the configure menu was:" >&2
            printf '%s\n' "$menu" >&2
            exit 1
        fi
        log "[wps] configure platform option $sel"
        printf '%s\n' "$sel" | ./configure --nowrf --build-grib2-libs

        # ungrib (the "compile ungrib" equivalent, without csh)
        make -i -r -C ungrib DEV_TOP="$srcdir" TARGET=ungrib.exe CPP_TARGET=UNGRIB all
        [ -e ungrib/src/ungrib.exe ] && ln -sf ungrib/src/ungrib.exe .
        # rd_intermediate (level counting for config_nfglevels)
        make -i -r -C util DEV_TOP="$srcdir" TARGET=rd_intermediate.exe CPP_TARGET=UTIL all
    } >>"$LOG" 2>&1 || fail_with_log "WPS build failed" "$LOG"
    [ -x "$srcdir/ungrib/src/ungrib.exe" ] || die "WPS build finished but ungrib.exe is missing (see $LOG)"
    [ -e "$srcdir/ungrib.exe" ] || ln -sf ungrib/src/ungrib.exe "$srcdir/ungrib.exe"
    [ -e "$srcdir/util/rd_intermediate.exe" ] || die "WPS build finished but rd_intermediate.exe is missing (see $LOG)"
    WPS_SRC="$srcdir"
    log "[wps] ungrib.exe + rd_intermediate.exe ready in $srcdir"
}

#--------------------------- 10. MPAS source + build ----------------------------
mpas_tarball_url() { printf 'https://github.com/MPAS-Dev/MPAS-Model/archive/refs/tags/v%s.tar.gz' "$MPAS_VERSION"; }
fetch_mpas()      { fetch_any "$TARBALL_DIR/mpas-${MPAS_VERSION}.tar.gz" "$(mpas_tarball_url)"; }
fetch_mpas_data() { fetch_any "$TARBALL_DIR/mpas-data-${MPAS_DATA_VERSION}.tar.gz" "${MPAS_DATA_URLS[@]}"; }

#--------------------------- JEDI stack fetches (--jedi) -----------------------
fetch_ecbuild()    { fetch_any "$TARBALL_DIR/ecbuild-${ECBUILD_VERSION}.tar.gz" "${ECBUILD_URLS[@]}"; }
fetch_expat()      { fetch_any "$TARBALL_DIR/expat-${EXPAT_VERSION}.tar.gz" "${EXPAT_URLS[@]}"; }
fetch_udunits()    { fetch_any "$TARBALL_DIR/udunits-${UDUNITS_VERSION}.tar.gz" "${UDUNITS_URLS[@]}"; }
fetch_gsl_lite()   { fetch_any "$TARBALL_DIR/gsl-lite-${GSL_LITE_VERSION}.tar.gz" "${GSL_LITE_URLS[@]}"; }
fetch_eigen()      { fetch_any "$TARBALL_DIR/eigen-${EIGEN_VERSION}.tar.gz" "${EIGEN_URLS[@]}"; }
fetch_netcdf_cxx() { fetch_any "$TARBALL_DIR/netcdf-cxx4-${NETCDF_CXX_VERSION}.tar.gz" "${NETCDF_CXX_URLS[@]}"; }
fetch_lapack()     { fetch_any "$TARBALL_DIR/lapack-${LAPACK_VERSION}.tar.gz" "${LAPACK_URLS[@]}"; }
fetch_boost()      { fetch_any "$TARBALL_DIR/boost_${BOOST_VERSION//./_}.tar.gz" "${BOOST_URLS[@]}"; }
fetch_esmf()       { fetch_any "$TARBALL_DIR/esmf-${ESMF_VERSION}.tar.gz" "${ESMF_URLS[@]}"; }

fetch_bundle() {
    # The bundle itself is a git repository; the JEDI component repos listed
    # in its CMakeLists.txt are cloned by CMake at configure time, so network
    # access is also required during the build phase (not just downloads).
    if [ -d "$SRC_DIR/mpas-bundle/.git" ]; then
        log "  cached: mpas-bundle ($SRC_DIR/mpas-bundle)"
        return 0
    fi
    if [ -n "$REPO_DIR" ] && [ -d "$REPO_DIR/mpas-bundle" ]; then
        log "  cloning mpas-bundle from the local repository copy $REPO_DIR/mpas-bundle"
        git clone "$REPO_DIR/mpas-bundle" "$SRC_DIR/mpas-bundle" \
            || die "git clone of the local mpas-bundle copy failed"
        git -C "$SRC_DIR/mpas-bundle" checkout -q "$BUNDLE_VERSION" \
            || warn "could not check out bundle tag $BUNDLE_VERSION in the local copy - continuing with its current state"
        return 0
    fi
    log "  cloning mpas-bundle $BUNDLE_VERSION (shallow)"
    GIT_LFS_SKIP_SMUDGE=1 git clone --depth 1 -b "$BUNDLE_VERSION" "$MPAS_BUNDLE_GIT" "$SRC_DIR/mpas-bundle" \
        || die "git clone of mpas-bundle failed"
}

build_mpas_source() {
    local tb="$TARBALL_DIR/mpas-${MPAS_VERSION}.tar.gz"
    log "[mpas] unpacking source to $SRC_DIR/MPAS-Model-${MPAS_VERSION}"
    rm -rf "$SRC_DIR/MPAS-Model-${MPAS_VERSION}"
    unpack "$tb" "$SRC_DIR"
    MPAS_SRC="$SRC_DIR/MPAS-Model-${MPAS_VERSION}"
    [ -d "$MPAS_SRC" ] || die "MPAS source directory not found after unpacking: $MPAS_SRC"

    # The git tarball does not ship the WRF physics lookup tables; normally
    # src/core_atmosphere/physics/checkout_data_files.sh would clone the whole
    # MPAS-Data repository to obtain them. We fetch the small version-pinned
    # MPAS-Data tag tarball instead (Guide Ch.2, step 2 - physics tables).
    local datatb="$TARBALL_DIR/mpas-data-${MPAS_DATA_VERSION}.tar.gz"
    local files_target="$MPAS_SRC/src/core_atmosphere/physics/physics_wrf/files"
    log "[mpas] installing WRF physics lookup tables from MPAS-Data v${MPAS_DATA_VERSION}"
    rm -rf "$SRC_DIR/MPAS-Data-${MPAS_DATA_VERSION}"
    unpack "$datatb" "$SRC_DIR"
    mkdir -p "$files_target"
    cp -f "$SRC_DIR/MPAS-Data-${MPAS_DATA_VERSION}/atmosphere/physics_wrf/files/"* "$files_target"/ \
        || die "could not copy physics tables into $files_target"
    rm -rf "$SRC_DIR/MPAS-Data-${MPAS_DATA_VERSION}"
    [ -f "$files_target/COMPATIBILITY" ] \
        || die "physics tables installed but COMPATIBILITY file missing in $files_target"
    log "[mpas] $(ls -1 "$files_target" | wc -l) physics table files installed in physics_wrf/files"
}

build_mpas_cores() {
    local LOG="$LOG_DIR/mpas-build.log"
    [ -n "$MPAS_SRC" ] || MPAS_SRC="$SRC_DIR/MPAS-Model-${MPAS_VERSION}"
    [ -d "$MPAS_SRC" ] || die "MPAS source not found at $MPAS_SRC - was it downloaded/unpacked?"

    local PRECISION_ARG=""
    [ "$PRECISION" = "single" ] && PRECISION_ARG="PRECISION=single"   # Guide Sec. 3.4

    # Guide Sec. 3.1/3.3: NETCDF, PNETCDF and PIO must point at the install
    # prefix; USE_PIO2=true because we built a PIO 2.x library.
    log "[mpas] compiling CORE=atmosphere (log: $LOG)"
    {
        export PATH="$PREFIX/bin:$PATH"
        export NETCDF="$PREFIX" PNETCDF="$PREFIX" PIO="$PREFIX"
        cd "$MPAS_SRC"
        make -j"$JOBS" gfortran CORE=atmosphere USE_PIO2=true $PRECISION_ARG \
             USER_LDFLAGS="-Wl,-rpath,$PREFIX/lib"
        # AUTOCLEAN=true: rebuild framework objects before the next core
        make -j"$JOBS" gfortran CORE=init_atmosphere USE_PIO2=true AUTOCLEAN=true $PRECISION_ARG
    } >>"$LOG" 2>&1 || fail_with_log "MPAS compilation failed" "$LOG"

    # Quick Start check: all three executables must exist
    local exe missing=""
    for exe in atmosphere_model init_atmosphere_model build_tables; do
        [ -x "$MPAS_SRC/$exe" ] || missing="$missing $exe"
    done
    [ -z "$missing" ] || die "MPAS build finished but missing executable(s):$missing (see $LOG)"
    log "[mpas] executables verified: atmosphere_model, init_atmosphere_model, build_tables"
}

#--------------------------- 11. run directory ---------------------------------
build_rundir() {
    [ -n "$MPAS_SRC" ] || MPAS_SRC="$SRC_DIR/MPAS-Model-${MPAS_VERSION}"
    local RUN_DIR="$PREFIX/run"
    log "[rundir] preparing $RUN_DIR (Quick Start Guide, steps 1-3)"
    mkdir -p "$RUN_DIR"

    # link the three executables into the run directory
    local exe
    for exe in atmosphere_model init_atmosphere_model build_tables; do
        [ -x "$MPAS_SRC/$exe" ] && ln -sf "$MPAS_SRC/$exe" "$RUN_DIR/$exe"
    done

    # physics lookup tables (Guide Ch.2: src/core_atmosphere/physics/physics_wrf/files/*)
    local tables="$MPAS_SRC/src/core_atmosphere/physics/physics_wrf/files"
    if [ -d "$tables" ]; then
        cp -f "$tables"/* "$RUN_DIR"/ 2>/dev/null || true
        log "[rundir] copied physics lookup tables from $tables"
    else
        warn "physics table directory not found: $tables"
    fi

    # default namelist / streams / stream_list templates (Guide Ch.2, step 3)
    # --norefresh (MPAS flag): keep any user-edited namelists already in place
    if [ "$NOREFRESH" = true ] && [ -f "$RUN_DIR/namelist.atmosphere" ]; then
        log "[rundir] --norefresh: keeping the existing namelist/streams files (templates not copied)"
    else
        local f
        for f in "$MPAS_SRC"/namelist.* "$MPAS_SRC"/streams.* "$MPAS_SRC"/stream_list.*; do
            [ -f "$f" ] && cp -f "$f" "$RUN_DIR"/
        done
        log "[rundir] copied namelist.*, streams.*, stream_list.* templates"
    fi
}

#--------------------------- 12. GEOG data (optional) ---------------------------
# WPS_GEOG terrestrial datasets are needed only to GENERATE "static" files for
# meshes that do not ship one (the variable-resolution meshes); MPAS reads
# them through config_geog_data_path exactly like WPS geogrid would.
fetch_geog()    { fetch_any "$TARBALL_DIR/geog_complete.tar.gz" "${GEOG_URLS[@]}"; }

build_geog() {
    local LOG="$LOG_DIR/geog.log"
    local dest="$PREFIX/geog"
    log "[geog] downloading + unpacking WPS_GEOG (geog_complete, ~2.8 GB compressed)"
    {
        mkdir -p "$dest"
        # tarball unpacks to WPS_GEOG/
        tar -xzf "$TARBALL_DIR/geog_complete.tar.gz" -C "$PREFIX"
    } >>"$LOG" 2>&1 || fail_with_log "GEOG unpack failed" "$LOG"
    if [ -d "$dest/WPS_GEOG" ]; then
        # normalize: the tarball may create $PREFIX/geog/WPS_GEOG
        rm -rf "$dest.old"
        [ -d "$dest/WPS_GEOG" ] && mv "$dest/WPS_GEOG" "$dest.new" && rm -rf "$dest" && mv "$dest.new" "$dest"
    fi
    [ -d "$dest/topo_gmted2010_30s" ] || die "GEOG data unpacked but $dest/topo_gmted2010_30s is missing (see $LOG)"
    log "[geog] WPS_GEOG datasets available in $dest"
}

#--------------------------- 13. post-processing tools -------------------------
# convert_mpas (github.com/mgduda/convert_mpas) is the interpolation tool used
# by the MPAS-Atmosphere tutorials: it remaps native MPAS output onto a
# regular lat-lon grid (output file latlon.nc, configured by the optional
# target_domain / include_fields files). The quick-look script draws standard
# panels from the latlon files with numpy + matplotlib when available.
fetch_convert_mpas() { fetch_any "$TARBALL_DIR/convert_mpas-${CONVERT_MPAS_REF}.tar.gz" "${CONVERT_MPAS_URLS[@]}"; }

build_convert_mpas() {
    local LOG="$LOG_DIR/convert_mpas.log"
    local tb="$TARBALL_DIR/convert_mpas-${CONVERT_MPAS_REF}.tar.gz"
    local srcdir="$SRC_DIR/convert_mpas-${CONVERT_MPAS_REF}"
    log "[convert_mpas] building (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    [ -d "$srcdir" ] || die "convert_mpas source not found after unpacking: $srcdir"
    {
        # the Makefile finds netCDF through nf-config/nc-config
        export PATH="$PREFIX/bin:$PATH"
        export NETCDF="$PREFIX"
        cd "$srcdir"
        make
    } >>"$LOG" 2>&1 || fail_with_log "convert_mpas build failed" "$LOG"
    [ -x "$srcdir/convert_mpas" ] || die "convert_mpas binary not found after build (see $LOG)"
    mkdir -p "$PREFIX/bin"
    ln -sf "$srcdir/convert_mpas" "$PREFIX/bin/convert_mpas"
    log "[convert_mpas] installed: $PREFIX/bin/convert_mpas"

    # quick-look plotting helper (runs on the latlon.nc files)
    write_quicklook_script "$PREFIX/bin/mpas_quicklook.py"
    log "[convert_mpas] quick-look helper installed: $PREFIX/bin/mpas_quicklook.py"
}

write_quicklook_script() {
    # writes a small numpy + matplotlib quick-look plotter; it uses the
    # netCDF4 module when present, falls back to h5py or scipy.io.netcdf,
    # and simply reports what is missing when none of them is installed.
    local out="$1"
    mkdir -p "$(dirname "$out")"
    cat > "$out" <<'QUICKLOOK_PY'
#!/usr/bin/env python3
"""mpas_quicklook.py -- quick-look PNG panels from convert_mpas latlon.nc files.

Usage: python3 mpas_quicklook.py FILE [FILE ...] [--out DIR]

Draws every standard panel it finds in the file(s): 2-m temperature, mean
sea-level pressure, 6-h / accumulated precipitation, CAPE, 10-m wind speed,
500-hPa height and simulated (10-cm) reflectivity. Requires numpy and
matplotlib; netCDF4, h5py or scipy provides the netCDF reader.
"""
import os
import sys

import numpy as np

try:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except ImportError:
    sys.exit("matplotlib (and numpy) are required for quick-look plots: "
             "pip install --user numpy matplotlib")

def open_nc(path):
    try:
        import netCDF4
        return netCDF4.Dataset(path, "r")
    except ImportError:
        pass
    try:
        import h5py
        return h5py.File(path, "r")
    except ImportError:
        pass
    from scipy.io import netcdf_file
    return netcdf_file(path, "r", mmap=False)

def getvar(nc, name):
    try:
        return nc.variables[name]      # netCDF4 / scipy
    except (KeyError, AttributeError):
        pass
    try:
        return nc[name]                # h5py
    except (KeyError, TypeError):
        pass
    return None

def dims_of(var):
    try:
        return var.dimensions
    except AttributeError:
        return getattr(var, "dims", ())

def read2d(nc, name):
    """Return (lat, lon, data) for a (time, lat, lon) or (lat, lon) field."""
    var = getvar(nc, name)
    if var is None:
        return None
    lat = getvar(nc, "lat")
    lon = getvar(nc, "lon")
    if lat is None or lon is None:
        return None
    lat = np.asarray(lat[:], dtype=float).ravel()
    lon = np.asarray(lon[:], dtype=float).ravel()
    data = np.asarray(var[:], dtype=float)
    for ax in (0,):
        if data.ndim == 3:
            data = data[-1]          # latest time slice
        if data.ndim == 3:           # (lat, lon, time)? -> last again
            data = data[:, :, -1]
    if data.shape[0] != len(lat) or data.shape[1] != len(lon):
        if data.shape[1] == len(lat) and data.shape[0] == len(lon):
            data = data.T
        else:
            return None
    return lat, lon, data

PANELS = [
    # (title, [variable candidates], units, cmap, colorbar fmt)
    ("2-m temperature", ["t2m", "T2M", "temperature_2m"], "K", "turbo"),
    ("mean sea-level pressure", ["mslp", "PMSL", "pmsl"], "Pa", "viridis"),
    ("CAPE", ["cape", "CAPE"], "J kg-1", "inferno"),
    ("10-m wind speed", ["__wspd10__", ], "m s-1", "viridis"),
    ("500-hPa height", ["height_500hPa", "height_500hpa"], "m", "viridis"),
    ("simulated reflectivity", ["refl10cm", "REFL10CM"], "dBZ", "nipy_spectral"),
    ("accumulated precipitation", ["__rain__"], "mm", "viridis"),
]

def wspd10(nc):
    u, v = getvar(nc, "u10"), getvar(nc, "v10")
    if u is None or v is None:
        return None
    d = read2d(nc, "u10")
    if d is None:
        return None
    lat, lon, udata = d
    vdata = np.asarray(v[:], dtype=float)
    vdata = vdata[-1] if vdata.ndim == 3 else vdata
    if vdata.shape != udata.shape:
        vdata = vdata.T
    return lat, lon, np.sqrt(udata ** 2 + vdata ** 2)

def rain(nc):
    """total accumulated precipitation from rainc + rainnc (mm)."""
    lat = lon = None
    total = None
    for name in ("rainnc", "rainc"):
        d = read2d(nc, name)
        if d is None:
            return None
        lat, lon, data = d
        total = data if total is None else total + data
    return (lat, lon, total) if total is not None else None

SPECIAL = {"__wspd10__": wspd10, "__rain__": rain}

def main(argv):
    files, outdir = [], None
    i = 1
    while i < len(argv):
        a = argv[i]
        if a == "--out" and i + 1 < len(argv):
            outdir = argv[i + 1]
            i += 2
        else:
            files.append(a)
            i += 1
    if not files:
        sys.exit(__doc__)
    made = 0
    for path in files:
        nc = open_nc(path)
        try:
            name0 = getvar(nc, "xtime")
            stamp = ""
            if name0 is not None:
                t = np.asarray(name0[:]).ravel()
                try:
                    s = t[-1]
                    if isinstance(s, bytes):
                        s = s.decode()
                    stamp = str(s).strip().replace(":", "").replace("-", "").replace(" ", "_")
                except Exception:
                    stamp = ""
            base = os.path.splitext(os.path.basename(path))[0]
            for title, candidates, units, cmap in PANELS:
                got = None
                for cand in candidates:
                    if cand in SPECIAL:
                        got = SPECIAL[cand](nc)
                    else:
                        got = read2d(nc, cand)
                    if got is not None:
                        break
                if got is None:
                    continue
                lat, lon, data = got
                fig, ax = plt.subplots(figsize=(9, 5), dpi=110)
                mesh = ax.pcolormesh(lon, lat, data, cmap=cmap, shading="auto")
                ax.set_xlabel("longitude (deg)")
                ax.set_ylabel("latitude (deg)")
                ax.set_title("%s  %s%s" % (base, title, ("  " + stamp) if stamp else ""))
                fig.colorbar(mesh, ax=ax, label=units)
                fig.tight_layout()
                if outdir is None:
                    outdir = os.path.join(os.path.dirname(os.path.abspath(path)), "plots")
                os.makedirs(outdir, exist_ok=True)
                slug = title.replace(" ", "_").replace("/", "-")
                out = os.path.join(outdir, "%s_%s.png" % (base, slug))
                fig.savefig(out)
                plt.close(fig)
                made += 1
                print("wrote %s" % out)
        finally:
            try:
                nc.close()
            except Exception:
                pass
    print("%d plot(s)" % made)

if __name__ == "__main__":
    main(sys.argv)
QUICKLOOK_PY
    chmod +x "$out"
}

#=========================== MPAS-JEDI stack (optional, --jedi) =================
# MPAS-JEDI is built with the JCSDA mpas-bundle CMake superbuild - the build
# method recommended by the MPAS-DA documentation (mpas_da.html) and the JEDI
# documentation. The bundle clones and builds the pinned JEDI components:
# jedi-cmake, eckit, fckit, atlas, oops, vader, saber, CRTMv3, ioda, ufo,
# MPAS-Model (v8.4.1) and mpas-jedi (release/4.0.1).
# The stages below first install the bundle's EXTERNAL prerequisites.

build_ecbuild() {
    local LOG="$LOG_DIR/jedi-ecbuild.log"
    local tb="$TARBALL_DIR/ecbuild-${ECBUILD_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/ecbuild-${ECBUILD_VERSION}"
    log "[ecbuild] cmake install (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_BUILD_TYPE=Release
        cmake --build build
        cmake --install build
    } >>"$LOG" 2>&1 || fail_with_log "ecbuild build failed" "$LOG"
}

build_expat() {
    local LOG="$LOG_DIR/jedi-expat.log"
    local tb="$TARBALL_DIR/expat-${EXPAT_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/expat-${EXPAT_VERSION}"
    log "[expat] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export CC=gcc
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "expat build failed" "$LOG"
}

build_udunits() {
    local LOG="$LOG_DIR/jedi-udunits.log"
    local tb="$TARBALL_DIR/udunits-${UDUNITS_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/udunits-${UDUNITS_VERSION}"
    log "[udunits] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export CC=gcc
        export CPPFLAGS="-I$PREFIX/include"    # expat was installed into $PREFIX
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "udunits build failed" "$LOG"
}

build_gsl_lite() {
    local LOG="$LOG_DIR/jedi-gsl-lite.log"
    local tb="$TARBALL_DIR/gsl-lite-${GSL_LITE_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/gsl-lite-${GSL_LITE_VERSION}"
    log "[gsl-lite] header-only cmake install (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5
        cmake --install build
    } >>"$LOG" 2>&1 || fail_with_log "gsl-lite build failed" "$LOG"
}

build_eigen() {
    local LOG="$LOG_DIR/jedi-eigen.log"
    local tb="$TARBALL_DIR/eigen-${EIGEN_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/eigen-${EIGEN_VERSION}"
    log "[eigen] header-only cmake install (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DBUILD_TESTING=OFF \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5
        cmake --install build
    } >>"$LOG" 2>&1 || fail_with_log "Eigen build failed" "$LOG"
}

build_netcdf_cxx() {
    local LOG="$LOG_DIR/jedi-netcdf-cxx4.log"
    local tb="$TARBALL_DIR/netcdf-cxx4-${NETCDF_CXX_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/netcdf-cxx4-${NETCDF_CXX_VERSION}"
    log "[netcdf-cxx4] cmake against netCDF-C in $PREFIX (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc CXX=mpicxx
        export NetCDF_ROOT="$PREFIX"
        # plugin sources include hdf5.h but the project adds no include path
        export CFLAGS="-I$PREFIX/include ${CFLAGS:-}"
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_PREFIX_PATH="$PREFIX" \
            -DNetCDF_ROOT="$PREFIX" \
            -DHDF5_ROOT="$PREFIX" \
            -DHDF5_NO_FIND_PACKAGE_CONFIG_FILE=ON \
            -DHDF5_C_COMPILER_EXECUTABLE="$PREFIX/bin/h5pcc" \
            -DHDF5_PREFER_PARALLEL=ON \
            -DCMAKE_DISABLE_FIND_PACKAGE_netCDF=ON \
            -DNCXX_ENABLE_TESTS=OFF \
            -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5 &&
        cmake --build build -j"$JOBS" &&
        cmake --install build
    } >>"$LOG" 2>&1 || fail_with_log "netCDF-C++ build failed" "$LOG"
}

build_lapack() {
    local LOG="$LOG_DIR/jedi-lapack.log"
    local tb="$TARBALL_DIR/lapack-${LAPACK_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/lapack-${LAPACK_VERSION}"
    log "[lapack] cmake configure + compile (reference BLAS + LAPACK; log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export CC=gcc
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_BUILD_TYPE=Release \
            -DCBLAS=ON \
            -DBUILD_SHARED_LIBS=ON \
            -DCMAKE_INSTALL_LIBDIR=lib \
            -DCMAKE_INSTALL_RPATH="$PREFIX/lib" \
            -DBUILD_TESTING=OFF \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5
        cmake --build build -j"$JOBS"
        cmake --install build
    } >>"$LOG" 2>&1 || fail_with_log "LAPACK build failed" "$LOG"
}

build_boost() {
    local LOG="$LOG_DIR/jedi-boost.log"
    local tb="$TARBALL_DIR/boost_${BOOST_VERSION//./_}.tar.gz"
    local srcdir="$SRC_DIR/boost_${BOOST_VERSION//./_}"
    log "[boost] bootstrap + b2 install (slowest JEDI prerequisite; log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export CC=gcc CXX=g++
        cd "$srcdir"
        ./bootstrap.sh --prefix="$PREFIX" --without-icu
        ./b2 -j"$JOBS" --without-python --without-mpi install
    } >>"$LOG" 2>&1 || fail_with_log "Boost build failed" "$LOG"
}

build_esmf() {
    local LOG="$LOG_DIR/jedi-esmf.log"
    local tb="$TARBALL_DIR/esmf-${ESMF_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/esmf-${ESMF_VERSION}"
    log "[esmf] make build (30-60 min; log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc CXX=mpicxx FC=mpifort
        export ESMF_DIR="$srcdir"
        export ESMF_COMPILER=gfortran
        export ESMF_COMM=mpich3
        export ESMF_BOPT=O
        export ESMF_ABI=64
        export ESMF_INSTALL_PREFIX="$PREFIX"
        cd "$srcdir"
        make -j"$JOBS"
        make install
    } >>"$LOG" 2>&1 || fail_with_log "ESMF build failed" "$LOG"

    # jedi-cmake's FindESMF module needs a reachable esmf.mk file
    local mk=""
    mk=$(find "$PREFIX" -maxdepth 3 -name esmf.mk -not -path "$PREFIX/src/*" 2>/dev/null | head -1)
    if [ -z "$mk" ]; then
        local bmk=""
        bmk=$(find "$srcdir" -maxdepth 1 -name esmf.mk 2>/dev/null | head -1)
        if [ -n "$bmk" ]; then
            mkdir -p "$PREFIX/lib"
            cp -f "$bmk" "$PREFIX/lib/esmf.mk"
            mk="$PREFIX/lib/esmf.mk"
        fi
    fi
    if [ -n "$mk" ]; then
        log "[esmf] esmf.mk found at $mk"
        export ESMFMKFILE="$mk"
    else
        warn "esmf.mk not found after ESMF install (check $LOG); the bundle may not detect ESMF"
    fi
}

build_mpas_jedi() {
    local LOG="$LOG_DIR/mpas-jedi.log"
    local BUNDLE_SRC="$SRC_DIR/mpas-bundle"
    local BUILD="$SRC_DIR/mpas-bundle-build"
    [ -d "$BUNDLE_SRC/.git" ] || die "mpas-bundle source not found at $BUNDLE_SRC - was it downloaded?"
    rm -rf "$BUILD"    # always configure the bundle from scratch

    # system tools the bundle needs: bison/flex (eckit SQL parser) and
    # Qhull (atlas TESSELATION feature, required by saber)
    command -v bison >/dev/null && command -v flex >/dev/null \
        && [ -f /usr/include/libqhull_r/libqhull_r.h ] \
        || die "MPAS-JEDI needs: sudo apt-get install bison flex libqhull-dev"
    # JEDI's FindNetCDF looks for libnetcdf_c++4, the CMake build of
    # netCDF-C++ installs libnetcdf-cxx4
    [ -e "$PREFIX/lib/libnetcdf-cxx4.so" ] \
        && ln -sfn libnetcdf-cxx4.so "$PREFIX/lib/libnetcdf_c++4.so"
    # bundle 4.0.1 pins are older than its oops 1.13.0 needs: atlas 0.35.0,
    # and eckit 1.27.0 (first with mpi::comm(std::string_view))
    sed -i -E -e '/PROJECT atlas /s/TAG 0\.34\.0/TAG 0.35.0/' \
              -e '/PROJECT eckit /s/TAG 1\.24\.4/TAG 1\.27\.0/' "$BUNDLE_SRC/CMakeLists.txt"

    # --precision maps to the bundle's MPAS_DOUBLE_PRECISION (default ON)
    local DPFLAG="ON"
    [ "$PRECISION" = "single" ] && DPFLAG="OFF"

    log "[mpas-jedi] configure + compile of mpas-bundle $BUNDLE_VERSION (log: $LOG)"
    log "[mpas-jedi] this clones ~15 JEDI repositories at configure time and can take 2-4 hours"
    {
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc CXX=mpicxx FC=mpifort
        export CMAKE_PREFIX_PATH="$PREFIX"
        export NetCDF_ROOT="$PREFIX" PnetCDF_ROOT="$PREFIX" PIO_ROOT="$PREFIX"
        export BOOST_ROOT="$PREFIX" LAPACK_ROOT="$PREFIX" UDUNITS2_ROOT="$PREFIX"
        export gsl_lite_DIR="$PREFIX/share/cmake/gsl-lite"
        export GIT_LFS_SKIP_SMUDGE=1   # tests are off: keep LFS data as pointers
        if [ "$WITH_ESMF" = true ]; then
            export ESMFMKFILE="${ESMFMKFILE:-$PREFIX/lib/esmf.mk}"
            export ESMF_ROOT="$PREFIX" ESMF_DIR="$PREFIX"
        fi
        mkdir -p "$BUILD"
        cd "$BUILD"
        cmake "$BUNDLE_SRC" \
            -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_INSTALL_PREFIX="$PREFIX/mpas-jedi" \
            -DCMAKE_BUILD_RPATH="$PREFIX/lib" \
            -DCMAKE_INSTALL_RPATH="$PREFIX/lib" \
            -DBUNDLE_SKIP_ECKIT=OFF \
            -DBUNDLE_SKIP_FCKIT=OFF \
            -DBUNDLE_SKIP_ATLAS=OFF \
            -DENABLE_OMP=ON \
            -DBUILD_IODA_CONVERTERS=OFF \
            -DBUILD_TESTING=OFF \
            -DENABLE_IODA_DATA=OFF \
            -DENABLE_UFO_DATA=OFF \
            -DENABLE_MPAS_JEDI_DATA=OFF \
            -DMPAS_DOUBLE_PRECISION=$DPFLAG
        make -j"$JOBS"
    } >>"$LOG" 2>&1 || fail_with_log "MPAS-JEDI bundle build failed" "$LOG"

    local exe missing=""
    for exe in mpasjedi_variational.x mpasjedi_hofx.x mpasjedi_hofx3d.x; do
        [ -x "$BUILD/bin/$exe" ] || missing="$missing $exe"
    done
    [ -z "$missing" ] || die "MPAS-JEDI build finished but missing executable(s):$missing (see $LOG)"
    MPAS_JEDI_BUILD="$BUILD"
    log "[mpas-jedi] executables verified in $BUILD/bin"
}

#--------------------------- env file ------------------------------------------
write_env_file() {
    local envf="$PREFIX/mpas-env.sh"
    cat > "$envf" <<EOF
#===============================================================================
# MPAS-Atmosphere environment (generated by install_mpas.sh v$SCRIPT_VERSION)
# Installed release: v$MPAS_VERSION ($PRECISION precision)
# Source this file before running or rebuilding MPAS:
#     source $envf
#===============================================================================
export MPAS_PREFIX="$PREFIX"
export NETCDF="\$MPAS_PREFIX"          # Guide Sec. 3.1
export PNETCDF="\$MPAS_PREFIX"         # Guide Sec. 3.1
export PIO="\$MPAS_PREFIX"             # Guide Sec. 3.1
export PATH="\$MPAS_PREFIX/bin:\$PATH"
export LD_LIBRARY_PATH="\$MPAS_PREFIX/lib:\${LD_LIBRARY_PATH:-}"
export MPAS_SRC="$MPAS_SRC"
EOF
    if [ "$WITH_WPS" = true ] || [ -x "$WPS_SRC/ungrib.exe" ]; then
        cat >> "$envf" <<EOF
export MPAS_WPS="$WPS_SRC"             # ungrib.exe / rd_intermediate.exe
EOF
    fi
    if [ -n "$GEOG_DATA_DIR" ]; then
        cat >> "$envf" <<EOF
export MPAS_GEOG="$GEOG_DATA_DIR"      # WPS_GEOG for "static" file generation
EOF
    fi
    cat >> "$envf" <<'EOF'
# Mesh decomposition helper (Guide Sec. 4.1):
#   gpmetis -minconn -contig -niter=200 graph.info <N MPI tasks>
# Workflow reminder (this script manages all of it):
#   ./install_mpas.sh --mkdomain NAME --mesh x1.40962   # create a domain
#   cd $MPAS_PREFIX/domains/NAME && ./mpas --run auto   # data -> ICs -> forecast
EOF
    log "wrote environment file: $envf"
}

write_mpas_jedi_env() {
    local envf="$PREFIX/mpas-jedi-env.sh"
    local BUILD="${MPAS_JEDI_BUILD:-$SRC_DIR/mpas-bundle-build}"
    cat > "$envf" <<EOF
#===============================================================================
# MPAS-JEDI (data assimilation) environment (generated by install_mpas.sh)
# Source AFTER mpas-env.sh:
#     source $PREFIX/mpas-env.sh
#     source $envf
#===============================================================================
export MPAS_JEDI_BUILD="$BUILD"
export MPAS_JEDI_SRC="$SRC_DIR/mpas-bundle"
export PATH="\$MPAS_JEDI_BUILD/bin:\$PATH"
# jedi-cmake / ioda / ufo variables (also used to rebuild the bundle):
export NetCDF_ROOT="\$MPAS_PREFIX"
export PnetCDF_ROOT="\$MPAS_PREFIX"
export PIO_ROOT="\$MPAS_PREFIX"
export UDUNITS2_ROOT="$PREFIX"
export gsl_lite_DIR="$PREFIX/share/cmake/gsl-lite"
export BOOST_ROOT="$PREFIX"
export LAPACK_ROOT="$PREFIX"
EOF
    if [ "$WITH_ESMF" = true ]; then
        cat >> "$envf" <<EOF
export ESMFMKFILE="${ESMFMKFILE:-$PREFIX/lib/esmf.mk}"
export ESMF_ROOT="$PREFIX"
export ESMF_DIR="$PREFIX"
EOF
    fi
    cat >> "$envf" <<'EOF'
# NCAR convention for MPAS runs (big-endian I/O on Fortran units 101-200):
export GFORTRAN_CONVERT_UNIT='big_endian:101-200'
# Notes:
#   - DA executables: mpasjedi_variational.x, mpasjedi_hofx.x (4D),
#     mpasjedi_hofx3d.x, mpasjedi_eda.x, mpasjedi_enkf.x, ... in
#     $MPAS_JEDI_BUILD/bin
#   - Test data (ioda-data/ufo-data/mpas-jedi-data) were cloned without LFS
#     content; install git-lfs, then "git lfs pull" inside those repos under
#     $MPAS_JEDI_SRC/ if you re-enable -DBUILD_TESTING=ON
#   - CRTM is built WITHOUT coefficient files; for satellite observations
#     download the CRTM coefficients (github.com/JCSDA-internal/crtm-coefficients)
#     and point the CRTM_COEFFICIENTS path at them
#   - Observations must first be converted to IODA format (ioda-converters
#     were not built; build them separately with -DBUILD_IODA_CONVERTERS=ON)
EOF
    log "wrote environment file: $envf"
}

#--------------------------- summary -------------------------------------------
print_summary() {
    local METIS_NOTE=""
    [ "$WITH_METIS" = true ] && METIS_NOTE=", METIS"
    echo
    echo "==============================================================================="
    echo " MPAS-Atmosphere $MPAS_VERSION installed successfully"
    echo "==============================================================================="
    echo "  Install prefix : $PREFIX"
    echo "  Source tree    : $PREFIX/src/MPAS-Model-$MPAS_VERSION"
    echo "  Run directory  : $PREFIX/run"
    echo "                   (executables, physics tables, namelist/streams templates)"
    echo "  Release state  : $PREFIX/.mpas-release"
    echo "  Libraries      : MPICH, zlib, HDF5, netCDF-C/F, PnetCDF, PIO 2.x${METIS_NOTE}"
    if [ "$WITH_WPS" = true ]; then
        echo "  WPS (ungrib)   : $WPS_SRC"
        echo "                   (ungrib.exe for GFS GRIB2, rd_intermediate.exe)"
    fi
    if [ "$WITH_POST_TOOLS" = true ]; then
        echo "  Post-processing: $PREFIX/bin/convert_mpas + $PREFIX/bin/mpas_quicklook.py"
    fi
    if [ -n "$GEOG_DATA_DIR" ]; then
        echo "  WPS_GEOG data  : $GEOG_DATA_DIR"
    fi
    echo
    echo "  Next steps - the whole workflow:"
    echo "    1. source $PREFIX/mpas-env.sh"
    echo "    2. ./install_mpas.sh --mkdomain myrun --mesh x1.40962"
    echo "       (or use --mesh list to pick a mesh; --mesh-dir for custom meshes)"
    echo "    3. cd $PREFIX/domains/myrun"
    echo "    4. ./mpas --getdata gfs --date \$(date -u +%Y%m%d) --cycle 00 --end 24"
    echo "    5. ./mpas --run auto        # ungrib -> ICs -> forecast (archives output)"
    echo "    6. ./mpas --post            # lat-lon remap + quick-look PNGs"
    echo
    echo "  Manual run directory (classic layout): $PREFIX/run"
    echo "    edit namelist.atmosphere / streams.atmosphere, then run the executables;"
    echo "    mesh partitioning for <N> MPI tasks (Guide Sec. 4.1):"
    echo "      gpmetis -minconn -contig -niter=200 graph.info <N>"
    echo
    echo "  Release management (rerun this script with):"
    echo "    --update            move to the newest available MPAS release"
    echo "                        (libraries are kept; the old source tree goes"
    echo "                         to MPAS-Model-<ver>.old, or is deleted with --scour)"
    echo "    --list / --listall  show the available releases"
    echo "    --install <ver>     install a specific release"
    echo "    --status            report the installation, meshes and domains"
    if [ "$WITH_JEDI" = true ]; then
        local JBUILD="${MPAS_JEDI_BUILD:-$SRC_DIR/mpas-bundle-build}"
        echo
        echo "  MPAS-JEDI (data assimilation):"
        echo "    bundle        : mpas-bundle $BUNDLE_VERSION (JEDI 2026.1 components)"
        echo "    build dir     : $JBUILD"
        echo "    executables   : $JBUILD/bin/mpasjedi_*.x"
        echo "                    (variational, hofx 4D, hofx3d, eda, enkf, ..."
        echo "                     see bin/ for the full list)"
        echo "    environment   : source $PREFIX/mpas-jedi-env.sh  (after mpas-env.sh)"
        echo "    documentation : https://www2.mmm.ucar.edu/projects/mpas/site/documentation/mpas_da.html"
    fi
    echo "==============================================================================="
}

install_self_copy() {
    # keep a copy of this script inside the prefix so the "./mpas" helpers of
    # every domain keep working even if the original is moved. Refreshed on
    # every run of a non-copy script so updates propagate automatically.
    local self target="$PREFIX/bin/install_mpas.sh"
    mkdir -p "$PREFIX/bin"
    self=$(readlink -f "$0" 2>/dev/null || echo "$0")
    [ "$self" = "$target" ] && return 0
    if ! cmp -s "$self" "$target" 2>/dev/null; then
        cp -f "$self" "$target"
        chmod +x "$target"
        log "installed helper copy: $target (used by the ./mpas domain helpers)"
    fi
}

#=========================== workflow: mesh catalog ===========================
# name | nominal dx (km) | suggested dt (s) | pre-generated static on the
# mesh download page | description.  dt follows the tutorial rule of thumb
# "5-6 seconds per km of grid spacing"; refine to taste with --dt.
MESH_TABLE="
x1.2562|480|2880|yes|480-km quasi-uniform global
x1.10242|240|1440|yes|240-km quasi-uniform global
x1.40962|120|720|yes|120-km quasi-uniform global
x1.163842|60|360|yes|60-km quasi-uniform global
x1.655362|30|180|yes|30-km quasi-uniform global
x1.2621442|15|90|yes|15-km quasi-uniform global
x1.5898242|7.5|45|yes|7.5-km quasi-uniform global
x1.10485762|3.75|24|yes|3.75-km quasi-uniform global
x1.256002|48|288|yes|~48-km quasi-uniform global
x1.1024002|22|132|yes|~22-km quasi-uniform global
x1.4096002|11|66|yes|~11-km quasi-uniform global
x1.23592962|1.5|9|yes|~1.5-km dense quasi-uniform global
x1.36864002|1.2|7|yes|~1.2-km dense quasi-uniform global
x1.41943042|1.1|7|yes|~1.1-km dense quasi-uniform global
x1.65536002|0.9|5|yes|~0.9-km dense quasi-uniform global
x1.4002|360|1800|yes|~360-km quasi-uniform global
x4.163842|25|150|no|92-25 km variable-resolution (CONUS)
x4.655362|12|72|no|46-12 km variable-resolution
x4.535554|15|90|no|60-15 km variable-resolution (CONUS)
x6.999426|10|60|no|60-10 km variable-resolution
x20.835586|3|18|no|60-3 km variable-resolution
x4.1572866|15|90|no|60-15 km variable-resolution (tropical)
x5.6488066|3|18|no|15-3 km circular refinement
x5.8060930|3|18|no|15-3 km elliptical refinement
"

list_meshes() {
    echo
    echo " MPAS-Atmosphere meshes (dx = nominal spacing, dt = suggested timestep)"
    echo
    printf '%s\n' "$MESH_TABLE" | awk -F'|' 'NF==5 && $1!="" {
        printf "   %-14s dx=%-6s dt=%-5s static=%-3s %s\n", $1, $2, $3, $4, $5
    }'
    echo
    log "static=yes: pre-generated static fields ship with the mesh (no GEOG data needed)"
    log "static=no : a static file is generated from WPS_GEOG (--geog / --geog-dir)"
    log "any other name from the mesh page also works:"
    log "   $MPAS_MESH_BASE/<name>.tar.gz"
    log "full catalog: https://www2.mmm.ucar.edu/projects/mpas/site/downloads/meshes.html"
}

mesh_lookup() {
    # mesh_lookup <name> -> sets MESH_DX_KM, MESH_DT_S, MESH_STATIC, MESH_DESC
    local row
    row=$(printf '%s\n' "$MESH_TABLE" | awk -F'|' -v n="$1" '$1==n{print; exit}')
    if [ -z "$row" ]; then
        MESH_DX_KM=""; MESH_DT_S=""; MESH_STATIC="unknown"; MESH_DESC=""
        return 1
    fi
    MESH_DX_KM=$(printf '%s' "$row" | cut -d'|' -f2)
    MESH_DT_S=$(printf '%s' "$row" | cut -d'|' -f3)
    MESH_STATIC=$(printf '%s' "$row" | cut -d'|' -f4)
    MESH_DESC=$(printf '%s' "$row" | cut -d'|' -f5)
    return 0
}

fetch_mesh() {
    # fetch_mesh <name> -> ensures $MESH_DIR/<name>/ holds grid/graph/parts
    # (+ static file when one is available). Cached downloads.
    local name="$1"
    local dir="$MESH_DIR/$name"
    if [ -f "$dir/$name.grid.nc" ]; then
        log "[mesh] cached: $dir"
    else
        mkdir -p "$dir"
        fetch_any "$TARBALL_DIR/$name.tar.gz" "$MPAS_MESH_BASE/$name.tar.gz"
        log "[mesh] unpacking $name.tar.gz"
        unpack "$TARBALL_DIR/$name.tar.gz" "$dir"
        [ -f "$dir/$name.grid.nc" ] || die "mesh tarball for $name did not contain $name.grid.nc"
    fi
    mesh_lookup "$name" || true
    if [ "${MESH_STATIC:-unknown}" = "unknown" ]; then
        # unknown mesh: probe the download page for a pre-generated static file
        local code
        code=$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 30 \
               "$MPAS_MESH_BASE/${name}_static.tar.gz" 2>/dev/null || echo ERR)
        [ "$code" = "200" ] && MESH_STATIC="yes" || MESH_STATIC="no"
    fi
    if [ "$MESH_STATIC" = "yes" ] && [ ! -f "$dir/$name.static.nc" ]; then
        fetch_any "$TARBALL_DIR/${name}_static.tar.gz" "$MPAS_MESH_BASE/${name}_static.tar.gz"
        log "[mesh] unpacking ${name}_static.tar.gz"
        unpack "$TARBALL_DIR/${name}_static.tar.gz" "$dir"
    fi
    gen_part_1 "$dir/$name.graph.info" "$dir/$name.graph.info.part."
    log "[mesh] $name ready in $dir$([ -f "$dir/$name.static.nc" ] && echo ' (with static file)' || echo '')"
}

gen_part_1() {
    # gen_part_1 <graph.info> <decomp-prefix>  -- a serial (1 MPI task) MPAS run
    # still reads <prefix>1; the mesh tarballs do not ship it, so synthesize
    # the trivial "every cell in block 1" decomposition from the graph header.
    local graph="$1" prefix="$2" n
    [ -f "$graph" ] || return 0
    [ -f "${prefix}1" ] && return 0
    n=$(awk 'NR==1{print $1}' "$graph")
    case "$n" in ''|*[!0-9]*) return 0 ;; esac
    awk -v n="$n" 'BEGIN{for (i=0;i<n;i++) print 1}' > "${prefix}1"
    log "[mesh] generated ${prefix}1 for serial (1 MPI task) runs"
}

ensure_partition() {
    # ensure_partition <mesh-dir> <mesh-name> <np>
    local dir="$1" name="$2" np="$3"
    local prefix="$dir/$name.graph.info.part."
    [ -f "${prefix}${np}" ] && return 0
    if [ -x "$PREFIX/bin/gpmetis" ]; then
        log "[run] computing graph partition for $np MPI tasks with gpmetis"
        gpmetis -minconn -contig -niter=200 "$dir/$name.graph.info" "$np" >/dev/null 2>&1 \
            || true
        [ -f "${prefix}${np}" ] && return 0
    fi
    local avail
    avail=$(ls -1 "$dir" 2>/dev/null | grep -oE '\.part\.[0-9]+$' | grep -oE '[0-9]+$' | sort -n | tr '\n' ' ' || true)
    die "no mesh partition for $np MPI tasks and gpmetis is unavailable.
available partitions: ${avail:-none} - pass --np N with one of them, or build METIS (drop --no-metis)"
}

find_ncdump() {
    if [ -x "$PREFIX/bin/ncdump" ]; then
        echo "$PREFIX/bin/ncdump"
    elif command -v ncdump >/dev/null 2>&1; then
        command -v ncdump
    else
        return 1
    fi
}

mesh_is_regional() {
    # mesh_is_regional <static-or-grid-file> -> "true"/"false"/"unknown"
    local f="$1" nc
    nc=$(find_ncdump) || { echo unknown; return 0; }
    if "$nc" -h "$f" 2>/dev/null | grep -q bdyMaskCell; then
        echo true
    else
        echo false
    fi
}

mesh_bbox() {
    # mesh_bbox <static-file> -> echoes "W E S N" (min/max with margin)
    # ncdump prints the values in radians, possibly in scientific notation
    local f="$1" nc vals
    nc=$(find_ncdump) || return 1
    local latmin latmax lonmin lonmax
    vals=$("$nc" -v latCell "$f" 2>/dev/null | awk '
        /latCell =/{ingress=1}
        ingress{gsub(/;/,""); gsub(/latCell =/,"");
                for(i=1;i<=NF;i++) if ($i ~ /^-?[0-9.]+(e[-+][0-9]+)?$/) lat=lat" "$i }
        END{n=split(lat,a," "); min=1e9; max=-1e9
            for(i=1;i<=n;i++){if(a[i]<min)min=a[i]; if(a[i]>max)max=a[i]}
            if(n>0 && min<=max) print min, max}' || true)
    [ -n "$vals" ] || return 1
    latmin=$(echo "$vals" | awk '{print $1}'); latmax=$(echo "$vals" | awk '{print $2}')
    vals=$("$nc" -v lonCell "$f" 2>/dev/null | awk '
        /lonCell =/{ingress=1}
        ingress{gsub(/;/,""); gsub(/lonCell =/,"");
                for(i=1;i<=NF;i++) if ($i ~ /^-?[0-9.]+(e[-+][0-9]+)?$/) lon=lon" "$i }
        END{n=split(lon,a," "); min=1e9; max=-1e9
            for(i=1;i<=n;i++){if(a[i]<min)min=a[i]; if(a[i]>max)max=a[i]}
            if(n>0 && min<=max) print min, max}' || true)
    [ -n "$vals" ] || return 1
    lonmin=$(echo "$vals" | awk '{print $1}'); lonmax=$(echo "$vals" | awk '{print $2}')
    # radians -> degrees (MPAS stores radians)
    awk -v la="$latmin" -v lb="$latmax" -v lo="$lonmin" -v lop="$lonmax" -v m="$GFS_MARGIN" \
        'BEGIN{pi=atan2(0,-1);
        a=la*180/pi; b=lb*180/pi; o=lo*180/pi; p=lop*180/pi;
        printf "%.2f %.2f %.2f %.2f", o-m, p+m, a-m, b+m}'
}

#--------------------------- workflow: small helpers --------------------------
conf_get() {
    # conf_get <key> <file> -> value (empty when missing)
    [ -f "$2" ] || return 0
    awk -F= -v k="$1" '$1==k{sub(/^[^=]*=/,""); print; exit}' "$2" | tr -d '[:space:]'
}

patch_nml() {
    # patch_nml <namelist-file> <key> <value>  (value formatted by the caller:
    # quotes for strings, dots for logicals)
    local f="$1" k="$2" v="$3"
    local esc=${v//\\/\\\\}; esc=${esc//&/\\&}
    if grep -qE "^[[:space:]]*${k}[[:space:]]*=" "$f"; then
        sed -i -E "s|^[[:space:]]*${k}[[:space:]]*=.*|    ${k} = ${esc}|" "$f"
    else
        warn "(namelist) option $k not found in $(basename "$f") - left as template default"
    fi
}

patch_stream() {
    # patch_stream <streams-file> <stream-name> <attribute> <value>
    local f="$1" s="$2" k="$3" v="$4" start end
    start=$(grep -n "name=\"$s\"" "$f" | head -1 | cut -d: -f1 || true)
    [ -n "$start" ] || return 1
    end=$(awk -v s="$start" 'NR>=s && /\/>|<\/stream>/{print NR; exit}' "$f")
    sed -i "${start},${end}s|$k=\"[^\"]*\"|$k=\"$v\"|" "$f"
    return 0
}

append_stream() {
    # append_stream <streams-file> <full-xml-block>  (inserted before </streams>)
    local f="$1" block="$2"
    awk -v b="$block" '
        { if ($0 ~ /<\/streams>/) { print b; print $0 } else print }
    ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

cycle_stamp() { # <YYYYMMDDHH> -> YYYY-MM-DD_HH
    date -u -d "${1:0:4}-${1:4:2}-${1:6:2} ${1:8:2}:00:00" "+%Y-%m-%d_%H" 2>/dev/null || echo ""
}

add_hours() { # <YYYYMMDDHH> <hours> -> YYYYMMDDHH
    # NB: no "+" before the hours - GNU date would parse "+24" as a time zone
    date -u -d "${1:0:4}-${1:4:2}-${1:6:2} ${1:8:2}:00:00 $2 hours" "+%Y%m%d%H" 2>/dev/null || echo ""
}

fmt_duration() { # <hours> -> d_hh:mm:ss (MPAS run_duration syntax)
    local d=$(( $1 / 24 )) r=$(( $1 % 24 ))
    printf '%d_%02d:00:00' "$d" "$r"
}

count_fg_levels() {
    # count_fg_levels <intermediate-file> -> prints the number of distinct
    # isobaric levels in the first-guess data (surface + sea-level are counted
    # separately by MPAS, hence the +2 done by the caller)
    local rd="$WPS_SRC/util/rd_intermediate.exe" f="$1"
    [ -x "$rd" ] || return 1
    "$rd" "$f" 2>/dev/null | awk '
        /^FIELD = /{f=$3}
        /^LEVEL = /{lv=$3+0.0
            if ((f=="TT"||f=="UU"||f=="VV"||f=="RH"||f=="HGT"||f=="SPECHUMD") \
                && lv>0 && lv<200000) seen[int(lv*100)]=1}
        END{n=0; for (k in seen) n++; print n}'
}

#--------------------------- workflow: domains ----------------------------------
pre_resolve_domain() {
    # runs before stage_preflight: binds DOMAIN_DIR (and the prefix the domain
    # belongs to) for --getdata / --run / --post, mirroring the "./mpas helper
    # in a domain" behavior of WRFall.
    local d="$DOMAIN_ARG"
    if [ -z "$d" ] && [ -f "$PWD/domain.conf" ]; then
        d="$PWD"
    fi
    if [ -z "$d" ]; then
        if [ -n "$GETDATA_ARG" ] || [ -n "$RUN_ARGS" ] || [ -n "$POST_ARG" ]; then
            die "no domain given: pass --domain NAME (or NAME under $PREFIX/domains), or run from inside a domain directory"
        fi
        return 0
    fi
    case "$d" in
        /*) DOMAIN_DIR="$d" ;;
        *)  DOMAIN_DIR="$PREFIX/domains/$d" ;;
    esac
    [ -f "$DOMAIN_DIR/domain.conf" ] \
        || die "not an MPAS domain: $DOMAIN_DIR (no domain.conf - create it with --mkdomain NAME)"
    DOMAIN_NAME=$(basename "$DOMAIN_DIR")
    local dom_prefix
    dom_prefix=$(conf_get mpas_prefix "$DOMAIN_DIR/domain.conf")
    if [ -n "$dom_prefix" ] && [ "$dom_prefix" != "$PREFIX" ]; then
        log "domain '$DOMAIN_NAME' belongs to prefix $dom_prefix - switching to it"
        PREFIX="$dom_prefix"
    fi
}

require_installation() {
    # the workflow phases need the phase-1 install to be present
    MPAS_SRC="$SRC_DIR/MPAS-Model-${INSTALLED_RELEASE:-$MPAS_VERSION}"
    [ -x "$MPAS_SRC/atmosphere_model" ] && [ -x "$MPAS_SRC/init_atmosphere_model" ] \
        || die "MPAS executables not found in $MPAS_SRC - run './install_mpas.sh --install current' first"
    [ -f "$MPAS_SRC/namelist.atmosphere" ] && [ -f "$MPAS_SRC/namelist.init_atmosphere" ] \
        || die "namelist/streams templates missing in $MPAS_SRC (they are generated when MPAS is compiled)"
}

make_domain() {
    # make_domain <name>
    local name="$1" mesh="$MESH_ARG" mdir="$MESH_DIR_ARG"
    [ -n "$mesh" ] || [ -n "$mdir" ] || die "--mkdomain needs --mesh NAME or --mesh-dir DIR (see --mesh list)"
    case "$name" in
        ''|*[!A-Za-z0-9._-]*) die "domain name '$name' may only contain letters, digits, dot, dash, underscore" ;;
    esac
    local dir="$DOMAINS_DIR/$name"
    [ -e "$dir" ] && die "domain already exists: $dir (remove it, or choose another name)"
    mkdir -p "$dir"

    # ---- mesh acquisition ----
    if [ -n "$mdir" ]; then
        [ -d "$mdir" ] || die "--mesh-dir: directory not found: $mdir"
        mdir=$(cd "$mdir" && pwd)
        local grid
        grid=$(ls -1 "$mdir"/*.grid.nc 2>/dev/null | head -1 || true)
        [ -n "$grid" ] || die "--mesh-dir: no <mesh>.grid.nc found in $mdir"
        mesh=$(basename "$grid" .grid.nc)
        D_MESH_DIR="$mdir"
    else
        case "$mesh" in
            x[0-9]*\.[0-9]*) ;;   # looks like an MPAS mesh name
            *) die "--mesh expects an MPAS mesh name like x1.40962 (see --mesh list)" ;;
        esac
        fetch_mesh "$mesh"
        D_MESH_DIR="$MESH_DIR/$mesh"
    fi
    D_MESH="$mesh"

    local grid_f="$D_MESH_DIR/$mesh.grid.nc"
    local graph_f="$D_MESH_DIR/$mesh.graph.info"
    [ -f "$grid_f" ] || die "mesh grid file missing: $grid_f"
    [ -f "$graph_f" ] || warn "mesh graph file missing: $graph_f (parallel runs will not be possible)"
    local static_f=""
    local f0
    for f0 in "$D_MESH_DIR/$mesh.static.nc" "$D_MESH_DIR"/*.static.nc; do
        [ -f "$f0" ] && static_f="$f0" && break
    done

    # ---- mesh metadata ----
    mesh_lookup "$mesh" || true
    local dx_km="${MESH_DX_KM:-}"
    local dt="${MESH_DT_S:-}"
    [ -n "$DT_ARG" ] && dt="$DT_ARG"
    if [ -z "$dt" ]; then
        die "no default timestep for mesh '$mesh' - pass --dt SECONDS (tutorial rule: 5-6 s per km of grid spacing)"
    fi
    # physics suite: default by resolution (Guide: convection-permitting below ~10 km)
    local suite="${SUITE_ARG:-}"
    if [ -z "$suite" ]; then
        if awk -v x="${dx_km:-999}" 'BEGIN{exit !(x<=8)}'; then
            suite="convection_permitting"
        else
            suite="mesoscale_reference"
        fi
    fi
    D_REGIONAL=$(mesh_is_regional "${static_f:-$grid_f}")

    # ---- populate the domain ----
    log "[mkdomain] creating $dir (mesh $mesh, dt=${dt}s, suite=$suite)"
    cd "$dir"
    ln -sf "$MPAS_SRC/init_atmosphere_model" .
    ln -sf "$MPAS_SRC/atmosphere_model" .
    ln -sf "$MPAS_SRC/build_tables" .
    for f0 in "$D_MESH_DIR"/*; do ln -sf "$f0" .; done
    # physics lookup tables (needed by atmosphere_model in its working dir)
    cp -f "$MPAS_SRC/src/core_atmosphere/physics/physics_wrf/files/"* "$dir"/ 2>/dev/null \
        || warn "could not copy WRF physics lookup tables into the domain"
    # pristine namelist/streams templates (the run driver re-patches from them)
    mkdir -p "$dir/.templates"
    local t
    for t in namelist.atmosphere namelist.init_atmosphere streams.atmosphere; do
        cp -f "$MPAS_SRC/$t" "$dir/.templates/$t" 2>/dev/null \
            || die "template $t missing from $MPAS_SRC - rebuild MPAS (make gfortran CORE=atmosphere ...)"
    done
    for t in "$MPAS_SRC"/stream_list.*; do
        [ -f "$t" ] && cp -f "$t" "$dir/"
    done
    cp -f "$dir/.templates/namelist.atmosphere" "$dir/namelist.atmosphere"
    cp -f "$dir/.templates/namelist.init_atmosphere" "$dir/namelist.init_atmosphere"
    cp -f "$dir/.templates/streams.atmosphere" "$dir/streams.atmosphere"

    # base patches that stay constant for the domain
    patch_nml namelist.atmosphere config_dt "$dt"
    if [ -n "$dx_km" ]; then
        patch_nml namelist.atmosphere config_len_disp "$(awk -v x="$dx_km" 'BEGIN{printf "%.0f", x*1000}')"
    fi
    patch_nml namelist.atmosphere config_physics_suite "'$suite'"
    patch_nml namelist.atmosphere config_apply_lbcs "$([ "$D_REGIONAL" = true ] && echo .true. || echo .false.)"
    patch_nml namelist.atmosphere config_block_decomp_file_prefix "'$mesh.graph.info.part.'"
    patch_stream streams.atmosphere input filename_template "$mesh.init.nc"
    patch_stream streams.atmosphere output output_interval "${OUT_INTERVAL}:00:00"
    patch_stream streams.atmosphere diagnostics output_interval "${OUT_INTERVAL}:00:00"

    # Thompson microphysics lookup tables (needed by convection_permitting,
    # generated by build_tables in the run directory)
    if [ -x "$MPAS_SRC/build_tables" ]; then
        ( ./build_tables >build_tables.log 2>&1 ) \
            || warn "build_tables failed (see $dir/build_tables.log) - required for the convection_permitting suite"
    fi

    mkdir -p GFS_Input ungrib mpas_output post logs

    # ---- domain.conf ----
    {
        echo "mpas_prefix=$PREFIX"
        echo "mesh=$mesh"
        echo "mesh_dir=$D_MESH_DIR"
        echo "dx_km=${dx_km:-unknown}"
        echo "dt=$dt"
        echo "precision=$PRECISION"
        echo "suite=$suite"
        echo "regional=$D_REGIONAL"
        echo "out_interval=$OUT_INTERVAL"
        echo "lbc_interval=$LBC_INTERVAL"
        echo "vert_levels=$VERT_LEVELS"
        echo "created=$(date '+%Y-%m-%d %H:%M:%S') by install_mpas.sh v$SCRIPT_VERSION"
    } > "$dir/domain.conf"

    # ---- the ./mpas helper (WRFall-style) ----
    local self
    self=$(readlink -f "$0" 2>/dev/null || echo "$0")
    cat > "$dir/mpas" <<EOF
#!/usr/bin/env bash
# helper for the MPAS domain "$name" - forwards everything to install_mpas.sh
# (e.g.: ./mpas --getdata gfs --end 24 ; ./mpas --run auto ; ./mpas --post)
MPAS_HOME="$PREFIX"
MPAS_INSTALLER="$self"
SELF_DIR="\$(cd "\$(dirname "\$0")" && pwd)"
# prefer the original installer (picks up updates), fall back to the prefix copy
if [ -x "\$MPAS_INSTALLER" ]; then
    exec bash "\$MPAS_INSTALLER" --domain "\$SELF_DIR" "\$@"
fi
if [ -x "\$MPAS_HOME/bin/install_mpas.sh" ]; then
    exec bash "\$MPAS_HOME/bin/install_mpas.sh" --domain "\$SELF_DIR" "\$@"
fi
echo "broken helper: no install_mpas.sh found under \$MPAS_HOME" >&2
exit 1
EOF
    chmod +x "$dir/mpas"

    # ---- domain_env.sh ----
    cat > "$dir/domain_env.sh" <<EOF
# source this to attach the domain to your shell environment
export MPAS_PREFIX="$PREFIX"
export MPAS_DOMAIN="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"
export MPAS_MESH="$mesh"
export NETCDF="\$MPAS_PREFIX"
export PNETCDF="\$MPAS_PREFIX"
export PIO="\$MPAS_PREFIX"
export PATH="\$MPAS_PREFIX/bin:\$PATH"
export LD_LIBRARY_PATH="\$MPAS_PREFIX/lib:\${LD_LIBRARY_PATH:-}"
EOF

    # ---- README ----
    cat > "$dir/README" <<EOF
MPAS-Atmosphere domain: $name
mesh: $mesh$([ -n "$dx_km" ] && echo " (~${dx_km} km nominal spacing)") | suite: $suite
timestep: ${dt}s | precision: $PRECISION | regional: $D_REGIONAL

  ./mpas --getdata gfs --date YYYYMMDD --cycle 00 --end 24   # GFS GRIB2
  ./mpas --run [auto | YYYYMMDD CC HH]                       # ICs + forecast
  ./mpas --post [--res 0.5] [--bbox W E S N]                 # lat-lon + plots
  ./mpas --status                                            # this summary

  useful knobs: --np N (MPI ranks, default min(cores,4)), --hours N,
  --spechumd, --fg-levels N, --vtable FILE, --met-prefix P,
  --sst-update --sst-dir DIR (SST/sea-ice updates from user-prepared
  SST:YYYY-MM-DD_HH intermediate files).

  outputs:   mpas_output/YYYYMMDDHH/  (history/diag/restart/lbc archived)
  post:      post/YYYYMMDDHH/         (latlon.*.nc, plots/*.png)
  the ./mpas driver re-patches namelist/streams before every run; your edits
  to namelist.atmosphere WILL BE OVERWRITTEN by --run - keep custom settings
  in the --flags of the driver (e.g. --dt), or run the executables by hand.
  restart:   edit namelist.atmosphere (config_start_time + &restart
             config_do_restart = true) and point the input stream at the
             restart.*.nc file of the archived cycle, then run
             mpirun -n N ./atmosphere_model yourself.
EOF

    install_self_copy || true
    echo
    log "domain created: $dir"
    log "mesh            : $mesh${MESH_DESC:+ ($MESH_DESC)}"
    [ -z "$static_f" ] && warn "no pre-generated static file for mesh $mesh - --run will generate one (needs --geog / --geog-dir)" || log "static file     : $static_f"
    log "next:"
    log "  cd $dir"
    log "  ./mpas --getdata gfs --date \$(date -u +%Y%m%d) --cycle 00 --end 24"
    log "  ./mpas --run auto"
    log "  ./mpas --post"
}

#--------------------------- workflow: data (phase 3) ---------------------------
gfs_nomads_url() {
    # gfs_nomads_url <file> [W E S N] -> filter URL for one GRIB2 file.
    # The NOMADS grid runs 0..360 degrees of longitude, so a -180..180 box is
    # normalized here (a box straddling the prime meridian widens to 0..360,
    # like WRFall does).
    local file="$1" bbox="$2"
    local qs="file=$file" v l
    for v in $GFS_VARS; do qs="$qs&var_${v}=on"; done
    [ "$SPECHUMD" = true ] && qs="$qs&var_SPHF=on"
    for l in $GFS_PLEVS; do qs="$qs&lev_${l}_mb=on"; done
    for l in $GFS_OLEVS; do qs="$qs&lev_${l}=on"; done
    if [ -n "$bbox" ]; then
        set -- $bbox
        local w e s n
        w=$(awk -v x="$1" 'BEGIN{y=x%360; if (y<0) y+=360; printf "%.4f", y}')
        e=$(awk -v x="$2" 'BEGIN{y=x%360; if (y<0) y+=360; printf "%.4f", y}')
        s="$3"; n="$4"
        if awk -v a="$w" -v b="$e" 'BEGIN{exit !(a>b)}'; then
            w=0; e=360
        fi
        qs="$qs&subregion=&leftlon=$w&rightlon=$e&toplat=$n&bottomlat=$s"
    fi
    qs="$qs&dir=%2Fgfs.${IC_DATE:-00000000}%2F${IC_CYCLE}%2Fatmos"
    printf '%s?%s' "$GFS_NOMADS_FILTER" "$qs"
}

gfs_aws_url() {
    # gfs_aws_url <date> <cycle> <file>
    printf '%s.%s/%s/atmos/%s' "$GFS_AWS_BASE" "$1" "$2" "$3"
}

getdata_gfs() {
    local dom_cycle="${IC_DATE}${IC_CYCLE}"
    if [ -z "$IC_DATE" ]; then
        IC_DATE=$(date -u +%Y%m%d)
        dom_cycle="${IC_DATE}${IC_CYCLE}"
    fi
    local data_dir="$DOMAIN_DIR/GFS_Input/$dom_cycle"
    mkdir -p "$data_dir"

    # download area: explicit --bbox wins; otherwise regional meshes shrink
    # the request to the mesh extent + margin (like WRFall)
    local bbox="$BBOX_ARG"
    if [ -z "$bbox" ]; then
        if [ "$D_REGIONAL" = true ]; then
            local static_f mesh_b
            for static_f in "$D_MESH_DIR/$D_MESH.static.nc" "$D_MESH_DIR"/*.static.nc; do
                [ -f "$static_f" ] && break
            done
            if [ -f "${static_f:-}" ]; then
                mesh_b=$(mesh_bbox "$static_f") && bbox="$mesh_b" \
                    && log "[getdata] regional mesh detected - download area (W E S N): $bbox (margin ${GFS_MARGIN} deg)"
            fi
        fi
    else
        log "[getdata] using explicit area (W E S N): $bbox"
    fi
    [ "$GFS_FULL" = true ] && log "[getdata] --full: downloading complete AWS files (no subsetting)"

    local h file out ok=0 fail=0 skipped=0
    log "[getdata] GFS $IC_DATE ${IC_CYCLE}Z f$(printf %03d "$IC_START")-f$(printf %03d "$IC_END") every ${IC_STEP}h -> $data_dir"
    h=$IC_START
    while [ "$h" -le "$IC_END" ]; do
        file=$(printf 'gfs.t%sz.pgrb2.%s.f%03d' "$IC_CYCLE" "$GFS_RES" "$h")
        out="$data_dir/${IC_DATE}${IC_CYCLE}_$file"
        if [ -s "$out" ] && [ "$FORCE" = false ]; then
            log "  [skip] $(basename "$out")"
            skipped=$((skipped+1))
        else
            rm -f "$out"
            log "  [get ] $file"
            if [ "$GFS_FULL" = true ]; then
                if fetch_one "$(gfs_aws_url "$IC_DATE" "$IC_CYCLE" "$file")" "$out"; then
                    ok=$((ok+1))
                else
                    fail=$((fail+1)); warn "  [FAIL] $file"
                fi
            else
                local url
                url=$(gfs_nomads_url "$file" "$bbox")
                if curl -fsSL --connect-timeout 30 --retry 2 --max-time 900 -o "$out" "$url" 2>/dev/null; then
                    ok=$((ok+1))
                else
                    rm -f "$out"
                    warn "  [nomads FAIL] $file - falling back to the AWS full file"
                    if fetch_one "$(gfs_aws_url "$IC_DATE" "$IC_CYCLE" "$file")" "$out"; then
                        ok=$((ok+1))
                    else
                        fail=$((fail+1)); warn "  [FAIL] $file (cycle not published yet, or too old for NOMADS)"
                    fi
                fi
            fi
        fi
        h=$((h+IC_STEP))
    done
    log "[getdata] done: $ok downloaded, $skipped cached, $fail failed ($data_dir)"
    [ "$fail" -eq 0 ] || warn "some files failed - cycles usually publish within ~4 hours; re-run the same command later to fill gaps"
    if [ "$fail" -gt 0 ] && [ "$ok" -eq 0 ] && [ "$skipped" -eq 0 ]; then
        die "nothing could be downloaded - check the date/cycle ($IC_DATE ${IC_CYCLE}Z) and the network"
    fi
    log "[getdata] next: ./mpas --run $dom_cycle (from inside the domain)"
}

#--------------------------- workflow: ungrib + ICs (phase 4) -------------------
link_grib_files() {
    # link_grib_files <grib-dir> <cycle-key> -> creates gribfile.* in the cwd
    local gribdir="$1" cycle="$2" f idx=0
    local letters=(a b c d e f g h i j k l m n o p q r s t u v w x y z)
    rm -f gribfile.*
    for f in $(ls -1 "$gribdir" | grep -E "_gfs\.t[0-9]{2}z\.pgrb2\." | sort); do
        local ext="${letters[$((idx % 26))]}"
        [ "$idx" -ge 26 ] && ext="${letters[$(( (idx / 26) - 1 ))]}$ext"
        ln -sf "$gribdir/$f" "gribfile.$ext"
        idx=$((idx+1))
    done
    [ "$idx" -gt 0 ] || die "no GFS GRIB2 files for cycle $cycle found in $gribdir"
}

run_ungrib_stage() {
    # run_ungrib_stage <cycle YYYYMMDDHH> <start-hour> <end-hour>
    local cycle="$1" start_h="$2" end_h="$3"
    local gribdir="$DOMAIN_DIR/GFS_Input/$cycle"
    [ -d "$gribdir" ] || die "no downloaded GFS data for cycle $cycle in $gribdir (run ./mpas --getdata gfs ... first)"
    local start_ts end_ts
    start_ts="$(cycle_stamp "$cycle"):00:00"
    end_ts="$(cycle_stamp "$(add_hours "$cycle" "$end_h")"):00:00"
    log "[ungrib] GRIB2 -> intermediate files (prefix $MET_PREFIX) for f$(printf %03d "$start_h")..f$(printf %03d "$end_h")"
    (
        cd "$DOMAIN_DIR/ungrib"
        rm -f "${MET_PREFIX}:"* gribfile.*
        link_grib_files "$gribdir" "$cycle"
        cat > namelist.wps <<EOF
&share
 wrf_core = 'ARW',
 start_date = '$start_ts',
 end_date = '$end_ts',
 interval_seconds = $((IC_STEP * 3600)),
/
&ungrib
 prefix = '$MET_PREFIX',
/
EOF
        # vtable (custom, or Vtable.GFS from WPS; --spechumd appends an SPFH row)
        vt=$(resolve_vtable)
        ln -sf "$vt" Vtable
        "$WPS_SRC/ungrib.exe" >ungrib_driver.log 2>&1 || exit 1
    ) || die "ungrib failed - see $DOMAIN_DIR/ungrib/ungrib_driver.log and $DOMAIN_DIR/ungrib/ungrib.log"
    [ -f "$DOMAIN_DIR/ungrib/${MET_PREFIX}:$(cycle_stamp "$cycle")" ] \
        || die "ungrib produced no intermediate file for $(cycle_stamp "$cycle") - check $DOMAIN_DIR/ungrib/ungrib.log"
    log "[ungrib] intermediate files ready in $DOMAIN_DIR/ungrib (${MET_PREFIX}:YYYY-MM-DD_HH)"
}

resolve_vtable() {
    # echoes the Vtable to use; --spechumd appends a specific-humidity row
    local vt="${VTABLE_ARG:-}"
    if [ -z "$vt" ]; then
        vt="$WPS_SRC/ungrib/Variable_Tables/Vtable.GFS"
        if [ "$SPECHUMD" = true ]; then
            mkdir -p "$PREFIX/etc"
            vt="$PREFIX/etc/Vtable.GFS.spechumd"
            if [ ! -f "$vt" ]; then
                cp "$WPS_SRC/ungrib/Variable_Tables/Vtable.GFS" "$vt"
                printf '  53 | 100  |   *  |      | SPECHUMD | kg kg-1 | Specific humidity |  0 |  1 |  7 | 100 |\n' >> "$vt"
            fi
        fi
    fi
    [ -f "$vt" ] || die "Vtable not found: $vt"
    echo "$vt"
}

write_streams_init() {
    # write_streams_init <stage: static|init|sst|lbc> <input-file> <output-file> [lbc-interval]
    # writes streams.init_atmosphere in the CURRENT directory, following the
    # layouts used by the MPAS-Atmosphere tutorial (per-stage streams files)
    local stage="$1" input="$2" output="$3" lbcint="${4:-}"
    {
        echo '<streams>'
        echo ' <immutable_stream name="input"'
        echo '         type="input"'
        echo "         filename_template=\"$input\""
        echo '         input_interval="initial_only" />'
        case "$stage" in
            static|init)
                echo ' <immutable_stream name="output"'
                echo '         type="output"'
                echo "         filename_template=\"$output\""
                echo '         packages="initial_conds"'
                echo '         output_interval="initial_only" />' ;;
            sst)
                echo ' <stream name="surface"'
                echo '         type="output"'
                echo "         filename_template=\"$output\""
                echo '         filename_interval="none"'
                echo '         packages="sfc_update"'
                echo "         output_interval=\"$SST_INTERVAL\" />" ;;
            lbc)
                echo ' <immutable_stream name="lbc"'
                echo '         type="output"'
                echo "         filename_template=\"$output\""
                echo '         filename_interval="output_interval"'
                echo '         packages="lbcs"'
                echo "         output_interval=\"$lbcint\" />" ;;
            *) die "internal: unknown streams stage '$stage'" ;;
        esac
        echo '</streams>'
    } > streams.init_atmosphere
}

ensure_static_file() {
    # sets STATIC_FILE_OUT (a path); generates a static file when the mesh
    # does not ship one (needs GEOG data). Run from the domain pipeline.
    local static_f f0
    STATIC_FILE_OUT=""
    for f0 in "$DOMAIN_DIR/$D_MESH.static.nc" "$D_MESH_DIR/$D_MESH.static.nc" "$D_MESH_DIR"/*.static.nc; do
        [ -f "$f0" ] && static_f="$f0" && break
    done
    if [ -n "$static_f" ]; then
        STATIC_FILE_OUT="$static_f"
        return 0
    fi
    # generate from WPS_GEOG (Guide Sec. 7.2.1)
    [ -n "$GEOG_DATA_DIR" ] \
        || die "mesh $D_MESH has no pre-generated static file, and no WPS_GEOG data is configured.
   fix: ./install_mpas.sh --geog (downloads ~2.8 GB once), or --geog-dir /path/to/WPS_GEOG,
   then re-run; alternatively download the static file from the mesh page:
   $MPAS_MESH_BASE/${D_MESH}_static.tar.gz into $D_MESH_DIR"
    log "[static] generating $D_MESH.static.nc from $GEOG_DATA_DIR (run serially, can take a few minutes)"
    (
        cd "$D_MESH_DIR"
        cp -f "$DOMAIN_DIR/.templates/namelist.init_atmosphere" namelist.init_atmosphere
        patch_nml namelist.init_atmosphere config_init_case 7
        patch_nml namelist.init_atmosphere config_geog_data_path "'$GEOG_DATA_DIR/'"
        patch_nml namelist.init_atmosphere config_nvertlevels 1
        patch_nml namelist.init_atmosphere config_nsoillevels 1
        patch_nml namelist.init_atmosphere config_nfglevels 1
        patch_nml namelist.init_atmosphere config_nfgsoillevels 1
        patch_nml namelist.init_atmosphere config_static_interp .true.
        patch_nml namelist.init_atmosphere config_native_gwd_static .true.
        patch_nml namelist.init_atmosphere config_vertical_grid .false.
        patch_nml namelist.init_atmosphere config_met_interp .false.
        patch_nml namelist.init_atmosphere config_input_sst .false.
        patch_nml namelist.init_atmosphere config_frac_seaice .false.
        patch_nml namelist.init_atmosphere config_block_decomp_file_prefix "'$D_MESH.graph.info.part.'"
        write_streams_init static "$D_MESH.grid.nc" "$D_MESH.static.nc"
        [ -f "${D_MESH}.graph.info.part.1" ] || gen_part_1 "$D_MESH.graph.info" "$D_MESH.graph.info.part."
        rm -f "$D_MESH.static.nc"
        "$MPAS_SRC/init_atmosphere_model" > static.log 2>&1 || exit 1
        [ -f "$D_MESH.static.nc" ] || exit 1
    ) || die "static-file generation failed - see $D_MESH_DIR/static.log"
    log "[static] generated $D_MESH_DIR/$D_MESH.static.nc"
    ln -sf "$D_MESH_DIR/$D_MESH.static.nc" "$DOMAIN_DIR/"
    STATIC_FILE_OUT="$D_MESH_DIR/$D_MESH.static.nc"
}

run_init_stage() {
    # run_init_stage <cycle YYYYMMDDHH> <nfglevels> <init-file-name>
    local cycle="$1" nfg="$2" initf="$3"
    local stamp
    stamp=$(cycle_stamp "$cycle")
    log "[init] case 7: vertical grid + first-guess interpolation (nfglevels=$nfg)"
    (
        cd "$DOMAIN_DIR"
        cp -f .templates/namelist.init_atmosphere namelist.init_atmosphere
        patch_nml namelist.init_atmosphere config_init_case 7
        patch_nml namelist.init_atmosphere config_start_time "'$stamp:00:00'"
        patch_nml namelist.init_atmosphere config_nvertlevels "$VERT_LEVELS"
        patch_nml namelist.init_atmosphere config_nsoillevels 4
        patch_nml namelist.init_atmosphere config_nfglevels "$nfg"
        patch_nml namelist.init_atmosphere config_nfgsoillevels 4
        patch_nml namelist.init_atmosphere config_use_spechumd "$([ "$SPECHUMD" = true ] && echo .true. || echo .false.)"
        patch_nml namelist.init_atmosphere config_met_prefix "'ungrib/$MET_PREFIX'"
        patch_nml namelist.init_atmosphere config_static_interp .false.
        patch_nml namelist.init_atmosphere config_native_gwd_static .false.
        patch_nml namelist.init_atmosphere config_vertical_grid .true.
        patch_nml namelist.init_atmosphere config_met_interp .true.
        patch_nml namelist.init_atmosphere config_input_sst .false.
        patch_nml namelist.init_atmosphere config_frac_seaice .true.
        patch_nml namelist.init_atmosphere config_blend_bdy_terrain "$([ "$D_REGIONAL" = true ] && echo .true. || echo .false.)"
        patch_nml namelist.init_atmosphere config_block_decomp_file_prefix "'$D_MESH.graph.info.part.'"
        write_streams_init init "$D_MESH.static.nc" "$initf"
        rm -f "$initf"
        mpirun -n "${INIT_NP:-1}" ./init_atmosphere_model > init.log 2>&1 || exit 1
        [ -f "$initf" ] || exit 1
    ) || die "initial-condition generation failed - see $DOMAIN_DIR/init.log (+ log.init_atmosphere.*.out)"
    log "[init] $initf ready"
}

run_sst_stage() {
    # run_sst_stage <cycle YYYYMMDDHH> <hours> <sfc-file-name>
    local cycle="$1" hours="$2" sfcf="$3"
    local sstdir="${SST_DIR_ARG:-$DOMAIN_DIR/ungrib}"
    local sst_start sst_end
    sst_start=$(cycle_stamp "$cycle")
    sst_end=$(cycle_stamp "$(add_hours "$cycle" "$hours")")
    log "[sst] case 8: SST / sea-ice update file from SST:* intermediates in $sstdir"
    [ -f "$sstdir/SST:$sst_start" ] \
        || die "no SST intermediate file '$sstdir/SST:$sst_start'.
   prepare SST:YYYY-MM-DD_HH files with ungrib (e.g. OSTIA/GHRSSST GRIB and a
   matching Vtable, run elsewhere) and point --sst-dir at them"
    (
        cd "$DOMAIN_DIR"
        cp -f .templates/namelist.init_atmosphere namelist.init_atmosphere
        patch_nml namelist.init_atmosphere config_init_case 8
        patch_nml namelist.init_atmosphere config_start_time "'$sst_start:00:00'"
        patch_nml namelist.init_atmosphere config_stop_time "'$sst_end:00:00'"
        patch_nml namelist.init_atmosphere config_sfc_prefix "'$sstdir/SST'"
        patch_nml namelist.init_atmosphere config_fg_interval "$SST_INTERVAL"
        patch_nml namelist.init_atmosphere config_static_interp .false.
        patch_nml namelist.init_atmosphere config_native_gwd_static .false.
        patch_nml namelist.init_atmosphere config_vertical_grid .false.
        patch_nml namelist.init_atmosphere config_met_interp .false.
        patch_nml namelist.init_atmosphere config_input_sst .true.
        patch_nml namelist.init_atmosphere config_frac_seaice .true.
        patch_nml namelist.init_atmosphere config_block_decomp_file_prefix "'$D_MESH.graph.info.part.'"
        write_streams_init sst "$D_MESH.static.nc" "$sfcf"
        rm -f "$sfcf"
        mpirun -n "${INIT_NP:-1}" ./init_atmosphere_model > sst.log 2>&1 || exit 1
        [ -f "$sfcf" ] || exit 1
    ) || die "SST update generation failed - see $DOMAIN_DIR/sst.log"
    log "[sst] $sfcf ready"
}

run_lbc_stage() {
    # run_lbc_stage <cycle YYYYMMDDHH> <hours> <init-file-name>
    local cycle="$1" hours="$2" initf="$3"
    local lbc_start lbc_end lbcint
    lbc_start=$(cycle_stamp "$cycle")
    lbc_end=$(cycle_stamp "$(add_hours "$cycle" "$hours")")
    lbcint="${LBC_INTERVAL}:00:00"
    log "[lbc] case 9: lateral boundary files every ${LBC_INTERVAL}h for $lbc_start..$lbc_end (regional mesh)"
    # check that met intermediates exist for every boundary time first
    local t miss=0
    t=0
    while [ "$t" -le "$hours" ]; do
        [ -f "$DOMAIN_DIR/ungrib/${MET_PREFIX}:$(cycle_stamp "$(add_hours "$cycle" "$t")")" ] || miss=$((miss+1))
        t=$((t+LBC_INTERVAL))
    done
    if [ "$miss" -gt 0 ]; then
        die "$miss intermediate file(s) missing for the LBC times - re-run --getdata with
   --end $hours --step $LBC_INTERVAL and then --run again"
    fi
    (
        cd "$DOMAIN_DIR"
        cp -f .templates/namelist.init_atmosphere namelist.init_atmosphere
        patch_nml namelist.init_atmosphere config_init_case 9
        patch_nml namelist.init_atmosphere config_start_time "'$lbc_start:00:00'"
        patch_nml namelist.init_atmosphere config_stop_time "'$lbc_end:00:00'"
        patch_nml namelist.init_atmosphere config_met_prefix "'ungrib/$MET_PREFIX'"
        patch_nml namelist.init_atmosphere config_fg_interval $((LBC_INTERVAL * 3600))
        patch_nml namelist.init_atmosphere config_use_spechumd "$([ "$SPECHUMD" = true ] && echo .true. || echo .false.)"
        patch_nml namelist.init_atmosphere config_static_interp .false.
        patch_nml namelist.init_atmosphere config_native_gwd_static .false.
        patch_nml namelist.init_atmosphere config_vertical_grid .false.
        patch_nml namelist.init_atmosphere config_met_interp .true.
        patch_nml namelist.init_atmosphere config_input_sst .false.
        patch_nml namelist.init_atmosphere config_frac_seaice .false.
        patch_nml namelist.init_atmosphere config_blend_bdy_terrain .false.
        patch_nml namelist.init_atmosphere config_block_decomp_file_prefix "'$D_MESH.graph.info.part.'"
        write_streams_init lbc "$initf" 'lbc.$Y-$M-$D_$h.nc' "$lbcint"
        rm -f lbc.*.nc
        mpirun -n "${INIT_NP:-1}" ./init_atmosphere_model > lbc.log 2>&1 || exit 1
    ) || die "lateral-boundary generation failed - see $DOMAIN_DIR/lbc.log"
    local nlbc
    nlbc=$(ls -1 lbc.*.nc 2>/dev/null | wc -l || true)
    [ "$nlbc" -gt 0 ] || die "no lbc.*.nc files were produced (see $DOMAIN_DIR/lbc.log)"
    log "[lbc] $nlbc lbc.*.nc files ready"
}

run_forecast_stage() {
    # run_forecast_stage <cycle YYYYMMDDHH> <hours> <init-file> [sfc-file]
    local cycle="$1" hours="$2" initf="$3" sfcf="${4:-}"
    local np="$RUN_NP"
    local stamp endstamp
    stamp=$(cycle_stamp "$cycle")
    endstamp=$(cycle_stamp "$(add_hours "$cycle" "$hours")")
    log "[forecast] $hours h from $stamp with $np MPI rank(s) (dt=$D_DT s, suite $D_SUITE)"
    (
        cd "$DOMAIN_DIR"
        # namelist + streams for this cycle
        cp -f .templates/namelist.atmosphere namelist.atmosphere
        cp -f .templates/streams.atmosphere streams.atmosphere
        patch_nml namelist.atmosphere config_start_time "'$stamp:00:00'"
        patch_nml namelist.atmosphere config_run_duration "$(fmt_duration "$hours")"
        patch_nml namelist.atmosphere config_dt "$D_DT"
        if [ -n "$D_DX_KM" ] && [ "$D_DX_KM" != "unknown" ]; then
            patch_nml namelist.atmosphere config_len_disp "$(awk -v x="$D_DX_KM" 'BEGIN{printf "%.0f", x*1000}')"
        fi
        patch_nml namelist.atmosphere config_do_restart .false.
        patch_nml namelist.atmosphere config_sst_update "$([ -n "$sfcf" ] && echo .true. || echo .false.)"
        patch_nml namelist.atmosphere config_apply_lbcs "$([ "$D_REGIONAL" = true ] && echo .true. || echo .false.)"
        patch_nml namelist.atmosphere config_physics_suite "'$D_SUITE'"
        patch_nml namelist.atmosphere config_block_decomp_file_prefix "'$D_MESH.graph.info.part.'"
        patch_stream streams.atmosphere input filename_template "$initf"
        patch_stream streams.atmosphere output output_interval "${OUT_INTERVAL}:00:00"
        patch_stream streams.atmosphere diagnostics output_interval "${OUT_INTERVAL}:00:00"
        if [ -n "$sfcf" ]; then
            patch_stream streams.atmosphere surface filename_template "$sfcf"
            patch_stream streams.atmosphere surface input_interval "initial_only"
        else
            patch_stream streams.atmosphere surface input_interval "none" || true
        fi
        if [ "$D_REGIONAL" = true ]; then
            patch_stream streams.atmosphere lbc_in input_interval "${LBC_INTERVAL}:00:00" \
                || append_stream streams.atmosphere \
" <immutable_stream name=\"lbc_in\"
         type=\"input\"
         filename_template=\"lbc.\$Y-\$M-\$D_\$h.nc\"
         filename_interval=\"input_interval\"
         input_interval=\"${LBC_INTERVAL}:00:00\" />"
        else
            patch_stream streams.atmosphere lbc_in input_interval "none" || true
        fi
        ensure_partition "$D_MESH_DIR" "$D_MESH" "$np"
        # stale output of earlier runs in this domain would otherwise be
        # archived together with this cycle - remove them first
        rm -f history.*.nc diag.*.nc restart.*.nc lbc.*.nc
        mpirun -n "$np" ./atmosphere_model > forecast.log 2>&1 || exit 1
        # success: a history file at the end time, or at least one written no
        # later than one output interval before the end
        ok=0
        [ -f "history.${endstamp}.00.00.nc" ] && ok=1
        if [ "$ok" = 0 ]; then
            want_min=$(cycle_stamp "$(add_hours "$cycle" $(( hours > OUT_INTERVAL ? hours - OUT_INTERVAL : 0 )))")
            lasthist=$(ls -1 history.*.nc 2>/dev/null | sed 's/^history\.//; s/\.[0-9]*\.[0-9]*\.nc$//' | sort | tail -1 || true)
            [ -n "$lasthist" ] && awk -v a="$lasthist" -v b="$want_min" 'BEGIN{exit !(a>=b)}' && ok=1
        fi
        [ "$ok" = 1 ] || exit 1
    ) || die "forecast failed (or wrote no output near ${endstamp}) - see $DOMAIN_DIR/forecast.log and $DOMAIN_DIR/log.atmosphere.0000.out"
    log "[forecast] completed through $endstamp"
}

archive_cycle() {
    # archive_cycle <cycle YYYYMMDDHH> <hours> <init-file> [sfc-file]
    local cycle="$1" hours="$2" initf="$3" sfcf="${4:-}"
    local out="$DOMAIN_DIR/mpas_output/$cycle"
    mkdir -p "$out"
    if ls "$out"/history.*.nc >/dev/null 2>&1; then
        # a previous run of the same cycle lives there; it was overwritten by
        # this run, so replace it (prevents mixing two forecast lengths)
        log "[archive] replacing the previous archive of cycle $cycle"
        rm -f "$out"/history.*.nc "$out"/diag.*.nc "$out"/restart.*.nc "$out"/lbc.*.nc \
              "$out"/x*.init.*.nc "$out"/*.sfc_update.nc
    fi
    log "[archive] moving forecast output to $out"
    local f
    for f in "$DOMAIN_DIR"/history.*.nc "$DOMAIN_DIR"/diag.*.nc "$DOMAIN_DIR"/restart.*.nc \
             "$DOMAIN_DIR"/lbc.*.nc "$DOMAIN_DIR/$initf" "$DOMAIN_DIR/$sfcf"; do
        [ -f "$f" ] && mv -f "$f" "$out/"
    done
    cp -f "$DOMAIN_DIR/log.atmosphere.0000.out" "$out/" 2>/dev/null || true
    cp -f "$DOMAIN_DIR/log.init_atmosphere.0000.out" "$out/" 2>/dev/null || true
    {
        echo "cycle           : $cycle"
        echo "forecast hours  : $hours"
        echo "mesh            : $D_MESH (dt ${D_DT}s)"
        echo "physics suite   : $D_SUITE"
        echo "MPI ranks       : $RUN_NP (init: ${INIT_NP:-1})"
        echo "precision       : $PRECISION"
        echo "created         : $(date '+%Y-%m-%d %H:%M:%S') by install_mpas.sh v$SCRIPT_VERSION"
    } > "$out/run_info.txt"
    log "[archive] $out"
    log "[archive] history/diag files: $(ls -1 "$out" | grep -cE '^(history|diag)\.')"
}

run_parse_args() {
    # parse the tokens collected after --run into RUN_CYCLE / RUN_HOURS
    local -a tok
    read -ra tok <<< "$RUN_ARGS"
    if [ "${#tok[@]}" -eq 0 ]; then
        tok=(auto)
    fi
    case "${tok[0]}" in
        auto)
            [ "${#tok[@]}" -le 2 ] || die "--run takes: auto | YYYYMMDD CC HH [gfs] (got: $RUN_ARGS)"
            local latest
            latest=$(ls -1 "$DOMAIN_DIR/GFS_Input" 2>/dev/null | grep -E '^[0-9]{10}$' | sort | tail -1 || true)
            [ -n "$latest" ] || die "no downloaded GFS data in $DOMAIN_DIR/GFS_Input - run './mpas --getdata gfs --date YYYYMMDD --cycle 00 --end 24' first"
            RUN_CYCLE="$latest"
            ;;
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9])
            [ "${#tok[@]}" -ge 3 ] || die "--run needs DATE CYCLE HOURS (got: $RUN_ARGS)"
            case "${tok[1]}" in
                00|06|12|18) ;;
                *) die "--run cycle must be 00, 06, 12 or 18 (got '${tok[1]}')" ;;
            esac
            case "${tok[2]}" in
                ''|*[!0-9]*) die "--run hours must be a positive integer (got '${tok[2]}')" ;;
            esac
            [ "${tok[2]}" -gt 0 ] || die "--run hours must be > 0"
            RUN_CYCLE="${tok[0]}${tok[1]}"
            RUN_HOURS_REQ="${tok[2]}"
            ;;
        *) die "--run expects 'auto' or YYYYMMDD CC HH (got: '${tok[0]}')"
            ;;
    esac
    # optional trailing source token: --run auto gfs | --run DATE CC HH gfs
    local src=""
    if [ "${tok[0]}" = "auto" ]; then
        src="${tok[1]:-}"
    else
        src="${tok[3]:-}"
    fi
    case "$src" in
        ""|gfs) ;;
        *) die "only GFS is automated for --run; use --met-prefix/--vtable for other sources" ;;
    esac
}

run_pipeline() {
    # phase 4: ungrib -> static -> ICs -> (SST) -> (LBCs) -> forecast -> archive
    local cycle="$RUN_CYCLE" hours
    local gribdir="$DOMAIN_DIR/GFS_Input/$cycle"
    [ -d "$gribdir" ] || die "no GFS data for cycle $cycle - run --getdata first (have: $(ls -1 "$DOMAIN_DIR/GFS_Input" 2>/dev/null | tr '\n' ' '))"
    # use this prefix's MPI and libraries throughout the pipeline
    export PATH="$PREFIX/bin:$PATH"
    export LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}"

    # domain state
    D_MESH=$(conf_get mesh "$DOMAIN_DIR/domain.conf")
    D_MESH_DIR=$(conf_get mesh_dir "$DOMAIN_DIR/domain.conf")
    D_DT=$(conf_get dt "$DOMAIN_DIR/domain.conf")
    D_SUITE=$(conf_get suite "$DOMAIN_DIR/domain.conf")
    D_REGIONAL=$(conf_get regional "$DOMAIN_DIR/domain.conf")
    D_DX_KM=$(conf_get dx_km "$DOMAIN_DIR/domain.conf")
    local conf_ol conf_oi conf_ovl
    conf_ol=$(conf_get lbc_interval "$DOMAIN_DIR/domain.conf"); [ -n "$conf_ol" ] && LBC_INTERVAL="$conf_ol"
    conf_oi=$(conf_get out_interval "$DOMAIN_DIR/domain.conf"); [ -n "$conf_oi" ] && OUT_INTERVAL="$conf_oi"
    conf_ovl=$(conf_get vert_levels "$DOMAIN_DIR/domain.conf"); [ -n "$conf_ovl" ] && VERT_LEVELS="$conf_ovl"

    # WPS must be present (self-heal if it was skipped at install time)
    if [ ! -x "$WPS_SRC/ungrib/src/ungrib.exe" ] && [ ! -e "$WPS_SRC/ungrib.exe" ]; then
        log "[run] WPS/ungrib is missing - building it now (one-time)"
        fetch_wps
        run_stage "9-wps" "$STAMP_DIR/wps-${WPS_VERSION}.done" build_wps
    fi

    # how many forecast hours? --hours wins; then explicit --run arg; then the
    # data extent (regional runs are constrained by LBC availability)
    hours="${IC_HOURS:-${RUN_HOURS_REQ:-}}"
    if [ -z "$hours" ]; then
        local maxf
        maxf=$(ls -1 "$gribdir" 2>/dev/null | grep -oE 'f[0-9]{3}$' | sort | tail -1 | tr -d 'f' || true)
        maxf="${maxf:-0}"
        if [ "$D_REGIONAL" = true ]; then
            hours=$(( maxf / LBC_INTERVAL * LBC_INTERVAL ))
            [ "$hours" -le 0 ] && die "no forecast hours: --run needs --hours N or data through at least f$(printf %03d "$LBC_INTERVAL")"
        else
            hours=24
        fi
    fi
    if [ "$D_REGIONAL" = true ]; then
        # LBC coverage is verified inside run_lbc_stage before the forecast
        log "[run] regional mesh: lateral boundary files will be generated"
    fi

    # MPI ranks
    local np="${NP_ARG:-${MPAS_NP:-auto}}"
    if [ "$np" = "auto" ]; then
        local cores
        cores=$(nproc 2>/dev/null || echo 4)
        np=4; [ "$cores" -lt 4 ] && np="$cores"
    fi
    case "$np" in
        ''|*[!0-9]*) die "--np / MPAS_NP must be a positive integer (got: '$np')" ;;
    esac
    [ "$np" -ge 1 ] || die "--np / MPAS_NP must be >= 1"
    RUN_NP="$np"

    # if the domain.conf records "unknown" (ncdump was missing at creation
    # time), re-detect now: ncdump is installed with netCDF-C
    if [ "$D_REGIONAL" = "unknown" ]; then
        local sf0
        for sf0 in "$D_MESH_DIR/$D_MESH.static.nc" "$DOMAIN_DIR/$D_MESH.static.nc"; do
            if [ -f "$sf0" ]; then
                D_REGIONAL=$(mesh_is_regional "$sf0")
                break
            fi
        done
    fi

    # 1. ungrib (only f000 for global runs; regional runs need every LBC time)
    local ung_end=0
    [ "$D_REGIONAL" = true ] && ung_end="$hours"
    run_ungrib_stage "$cycle" 0 "$ung_end"

    # 2. first-guess level count -> config_nfglevels (Guide: number of pressure
    #    levels plus surface and sea-level slots)
    local nfg interm0
    interm0="$DOMAIN_DIR/ungrib/${MET_PREFIX}:$(cycle_stamp "$cycle")"
    nfg=$(count_fg_levels "$interm0" || true)
    case "$nfg" in ''|*[!0-9]*) nfg=0 ;; esac
    if [ -n "$FG_LEVELS_ARG" ]; then
        nfg="$FG_LEVELS_ARG"
        log "[init] using config_nfglevels=$nfg from --fg-levels"
    elif [ "$nfg" -gt 0 ]; then
        nfg=$((nfg + 2))
        log "[init] auto-detected $((nfg-2)) pressure levels -> config_nfglevels=$nfg"
    else
        nfg=44
        warn "could not count first-guess levels (is rd_intermediate present?) - using config_nfglevels=$nfg; override with --fg-levels if the init step complains"
    fi

    # 3. static file (pre-generated or generated on the spot)
    ensure_static_file
    local static_f="$STATIC_FILE_OUT"
    ln -sf "$static_f" "$DOMAIN_DIR/$D_MESH.static.nc" 2>/dev/null || true

    # 4. initial conditions
    local initf="$D_MESH.init.$cycle.nc"
    run_init_stage "$cycle" "$nfg" "$initf"

    # 5. SST update file (optional, user-supplied SST: intermediates)
    local sfcf=""
    if [ "$SST_UPDATE" = true ]; then
        sfcf="$D_MESH.sfc_update.nc"
        run_sst_stage "$cycle" "$hours" "$sfcf"
    fi

    # 6. lateral boundary files (regional meshes)
    if [ "$D_REGIONAL" = true ]; then
        run_lbc_stage "$cycle" "$hours" "$initf"
    fi

    # 7. forecast
    run_forecast_stage "$cycle" "$hours" "$initf" "$sfcf"

    # 8. archive
    archive_cycle "$cycle" "$hours" "$initf" "$sfcf"

    echo
    log "run complete: cycle $cycle, $hours h forecast, output in $DOMAIN_DIR/mpas_output/$cycle"
    log "post-process with: ./mpas --post $cycle"
}

#--------------------------- workflow: post-processing (phase 5) -----------------
post_cycle() {
    # convert_mpas on the archived output of a cycle + quick-look PNGs
    local cycle="${1:-$POST_CYCLE}"
    local srcdir="$DOMAIN_DIR/mpas_output/$cycle"
    [ -d "$srcdir" ] || die "no archived run for cycle $cycle under $DOMAIN_DIR/mpas_output (have: $(ls -1 "$DOMAIN_DIR/mpas_output" 2>/dev/null | tr '\n' ' '))"
    D_MESH=$(conf_get mesh "$DOMAIN_DIR/domain.conf")
    local postdir="$DOMAIN_DIR/post/$cycle"
    mkdir -p "$postdir"

    # convert_mpas must be present (self-heal)
    if [ ! -e "$PREFIX/bin/convert_mpas" ]; then
        log "[post] convert_mpas is missing - building it now (one-time)"
        fetch_convert_mpas
        run_stage "14-convert-mpas" "$STAMP_DIR/convert-mpas.done" build_convert_mpas
    fi

    # target lat-lon grid
    local bbox="$BBOX_ARG" res="$POST_RES"
    local nlat nlon startlat startlon endlat endlon
    if [ -n "$bbox" ]; then
        set -- $bbox
        nlat=$(awk -v s="$3" -v n="$4" -v r="$res" 'BEGIN{d=(n-s); print int(d/r)+1}')
        nlon=$(awk -v w="$1" -v e="$2" -v r="$res" 'BEGIN{d=(e-w); print int(d/r)+1}')
        startlat="$3"; endlat="$4"; startlon="$1"; endlon="$2"
    else
        nlat=$(awk -v r="$res" 'BEGIN{print int(180/r)+1}')
        nlon=$(awk -v r="$res" 'BEGIN{print int(360/r)+1}')
        startlat="-90"; endlat="90"; startlon="-180"; endlon="180"
    fi
    cat > "$postdir/target_domain" <<EOF
nlat = $nlat
nlon = $nlon
startlat = $startlat
endlat = $endlat
startlon = $startlon
endlon = $endlon
EOF
    [ -n "$POST_FIELDS" ] && cp -f "$POST_FIELDS" "$postdir/include_fields"
    log "[post] remapping cycle $cycle onto a $res-deg lat-lon grid (${nlat}x${nlon}) in $postdir"

    # which files?
    local pattern
    case "${POST_ARG:-diag}" in
        all)     pattern="(diag|history)" ;;
        history) pattern="history" ;;
        *)       pattern="diag" ;;
    esac
    # mesh source: the archived init file, else the mesh static file
    local meshsrc f0
    for f0 in "$srcdir/$D_MESH.init."*.nc "$D_MESH_DIR/$D_MESH.static.nc" "$D_MESH_DIR"/*.static.nc; do
        [ -f "$f0" ] && meshsrc="$f0" && break
    done
    [ -n "$meshsrc" ] || die "no mesh-info file found for convert_mpas (looked in $srcdir and $D_MESH_DIR)"

    local converted=0 f
    for f in "$srcdir"/*; do
        case "$(basename "$f")" in
            diag.*|history.*) ;;
            *) continue ;;
        esac
        echo "$(basename "$f")" | grep -qE "^${pattern}\." || continue
        (
            cd "$postdir"
            rm -f latlon.nc
            log "  convert_mpas: $(basename "$f")"
            "$PREFIX/bin/convert_mpas" "$meshsrc" "$f" >> convert_mpas.log 2>&1 || exit 1
            [ -f latlon.nc ] || exit 1
            mv -f latlon.nc "latlon.$(basename "$f")"
        ) || { warn "  convert_mpas failed on $(basename "$f") - see $postdir/convert_mpas.log"; continue; }
        converted=$((converted+1))
    done
    [ "$converted" -gt 0 ] || die "nothing was converted (pattern '$pattern', directory $srcdir)"

    # quick-look plots
    if [ "$POST_PLOT" = true ]; then
        if [ ! -f "$PREFIX/bin/mpas_quicklook.py" ]; then
            write_quicklook_script "$PREFIX/bin/mpas_quicklook.py"
        fi
        if command -v python3 >/dev/null 2>&1 \
           && python3 -c "import numpy, matplotlib" >/dev/null 2>&1; then
            log "[post] drawing quick-look panels with $PREFIX/bin/mpas_quicklook.py"
            python3 "$PREFIX/bin/mpas_quicklook.py" "$postdir"/latlon.*.nc --out "$postdir/plots" \
                || warn "quick-look plotting failed (see messages above)"
        else
            log "[post] skipping plots: python3 with numpy + matplotlib is not available
      (pip install --user numpy matplotlib to enable; files to plot: $postdir/latlon.*.nc)"
        fi
    fi
    echo
    log "post-processing done: $postdir"
    log "  lat-lon files : latlon.*.nc (target_domain documents the grid)"
    [ -d "$postdir/plots" ] && log "  quick-look    : $(ls -1 "$postdir/plots"/*.png 2>/dev/null | wc -l) PNG(s) in $postdir/plots"
}

#--------------------------- workflow: status -----------------------------------
print_status() {
    echo
    echo "==============================================================================="
    echo " MPAS installation status: $PREFIX"
    echo "==============================================================================="
    if [ -n "$INSTALLED_RELEASE" ]; then
        echo " installed release : v$INSTALLED_RELEASE ($(conf_get precision "$STATE_FILE"))"
    else
        echo " installed release : none"
    fi
    local s
    echo " build stamps      : $(ls -1 "$STAMP_DIR" 2>/dev/null | wc -l) in $STAMP_DIR"
    for s in mpich zlib hdf5 netcdf-c netcdf-fortran pnetcdf pio metis "wps-${WPS_VERSION}" geog convert-mpas; do
        [ -f "$STAMP_DIR/$s.done" ] && echo "   - $s"
    done
    [ -x "$WPS_SRC/ungrib.exe" ] && echo " WPS (ungrib)      : $WPS_SRC" || echo " WPS (ungrib)      : not built"
    [ -e "$PREFIX/bin/convert_mpas" ] && echo " convert_mpas      : $PREFIX/bin/convert_mpas" || echo " convert_mpas      : not built"
    [ -n "$GEOG_DATA_DIR" ] && echo " WPS_GEOG          : $GEOG_DATA_DIR"
    echo
    echo " meshes            : $MESH_DIR"
    local m
    for m in "$MESH_DIR"/*/; do
        [ -d "$m" ] || continue
        echo "   - $(basename "$m")$(ls "$m"/*.static.nc >/dev/null 2>&1 && echo ' [static]')"
    done
    echo
    echo " domains           : $DOMAINS_DIR"
    local d c ncycle
    for d in "$DOMAINS_DIR"/*/; do
        [ -f "$d/domain.conf" ] || continue
        c=$(conf_get mesh "$d/domain.conf")
        ncycle=$(ls -1 "$d/mpas_output" 2>/dev/null | wc -l || true)
        echo "   - $(basename "$d"): mesh $c, $ncycle run(s) archived"
    done
    echo "==============================================================================="
}

#--------------------------- main ----------------------------------------------
main() {
    log "==============================================================================="
    log " install_mpas.sh v$SCRIPT_VERSION - MPAS-Atmosphere end-to-end toolkit"
    log " phases: install -> domain -> data (GFS) -> run -> post-processing"
    log " build order per MPAS-Atmosphere User's Guide v8.4.2, Ch. 2-4"
    if [ "$UPDATE_MODE" = true ]; then
        log "mode              : update (target release: v$MPAS_VERSION)"
    elif [ "$INSTALL_MODE" = true ]; then
        log "mode              : install release v$MPAS_VERSION"
    fi
    log "==============================================================================="

    # "--mesh list" needs no installation and no prefix bookkeeping
    if [ "$MESH_ARG" = "list" ]; then
        list_meshes
        exit 0
    fi

    # bind the domain (if any) before the prefix is finalized
    pre_resolve_domain

    stage_preflight

    if [ "$STATUS_MODE" = true ]; then
        print_status
        exit 0
    fi

    # ---- phase 2: create a domain -----------------------------------------
    if [ -n "$MKDOMAIN_ARG" ]; then
        require_installation
        make_domain "$MKDOMAIN_ARG"
        exit 0
    fi

    # ---- workflow operations (phases 3-5) need the phase-1 installation ----
    local workflow_op=false
    [ -n "$GETDATA_ARG" ] && workflow_op=true
    [ -n "$RUN_ARGS" ] && workflow_op=true
    [ -n "$POST_ARG" ] && workflow_op=true
    [ -n "$MESH_ARG" ] && workflow_op=true
    [ -n "$DOMAIN_ARG" ] && workflow_op=true
    if [ -f "$PWD/domain.conf" ] && { [ -n "$GETDATA_ARG" ] || [ -n "$RUN_ARGS" ] || [ -n "$POST_ARG" ]; }; then
        workflow_op=true
    fi

    if [ "$workflow_op" = true ]; then
        require_installation
        # fill domain state for the selected domain
        if [ -n "$DOMAIN_DIR" ]; then
            D_MESH=$(conf_get mesh "$DOMAIN_DIR/domain.conf")
            D_MESH_DIR=$(conf_get mesh_dir "$DOMAIN_DIR/domain.conf")
            D_DT=$(conf_get dt "$DOMAIN_DIR/domain.conf")
            D_SUITE=$(conf_get suite "$DOMAIN_DIR/domain.conf")
            D_REGIONAL=$(conf_get regional "$DOMAIN_DIR/domain.conf")
        fi
        # dispatch
        if [ -n "$MESH_ARG" ]; then
            fetch_mesh "$MESH_ARG"
            exit 0
        fi
        if [ -n "$GETDATA_ARG" ]; then
            case "$GETDATA_ARG" in
                gfs) getdata_gfs ;;
                *) die "--getdata '$GETDATA_ARG' is not automated here.
   MPAS init_atmosphere reads WPS 'intermediate' files: produce them with ungrib
   yourself for other sources (e.g. Vtable.ECMWF), drop them into
   $DOMAIN_DIR/ungrib/ as <PREFIX>:YYYY-MM-DD_HH, and re-run --run with
   --met-prefix <PREFIX> --vtable <file>" ;;
            esac
            exit 0
        fi
        if [ -n "$RUN_ARGS" ]; then
            run_parse_args
            run_pipeline
            exit 0
        fi
        if [ -n "$POST_ARG" ]; then
            if [ -z "$POST_CYCLE" ]; then
                POST_CYCLE=$(ls -1 "$DOMAIN_DIR/mpas_output" 2>/dev/null | grep -E '^[0-9]{10}$' | sort | tail -1 || true)
                [ -n "$POST_CYCLE" ] || die "no archived runs under $DOMAIN_DIR/mpas_output - run './mpas --run' first"
                log "[post] auto-selected newest cycle: $POST_CYCLE"
            fi
            post_cycle "$POST_CYCLE"
            exit 0
        fi
        # --domain with no operation: show where things stand
        log "domain: $DOMAIN_NAME (mesh $D_MESH, $(ls -1 "$DOMAIN_DIR/mpas_output" 2>/dev/null | wc -l) archived run(s))"
        log "nothing to do - try --getdata gfs, --run [auto|YYYYMMDD CC HH] or --post"
        exit 0
    fi

    # ---- phase 1: installation ----
    check_installed_state

    if [ "$DOWNLOAD_ONLY" = false ]; then
        # Check the toolchain BEFORE the download phase: a missing cmake or
        # gfortran must stop the run here, not after minutes of transfers
        # (cached tarballs make a re-run's download phase nearly instant).
        check_build_tools
        # MPAS flow: confirm the plan with the user, retire any previous
        # release tree, then acquire the package files
        confirm_plan
        retire_old_source
        log "downloading all source tarballs into $TARBALL_DIR"
    fi

    fetch_mpich
    fetch_zlib
    fetch_hdf5
    fetch_netcdf_c
    fetch_netcdf_f
    fetch_pnetcdf
    fetch_pio
    if [ "$WITH_METIS" = true ]; then fetch_metis; fi
    if [ "$WITH_WPS" = true ]; then fetch_wps; fi
    fetch_mpas
    fetch_mpas_data
    if [ "$WITH_GEOG" = true ] && [ -z "$GEOG_DIR_CLI" ]; then fetch_geog; fi
    if [ "$WITH_POST_TOOLS" = true ]; then fetch_convert_mpas; fi
    if [ "$WITH_JEDI" = true ]; then
        fetch_ecbuild
        fetch_expat
        fetch_udunits
        fetch_gsl_lite
        fetch_eigen
        fetch_netcdf_cxx
        fetch_lapack
        fetch_boost
        if [ "$WITH_ESMF" = true ]; then fetch_esmf; fi
        fetch_bundle
    fi

    if [ "$DOWNLOAD_ONLY" = true ]; then
        if [ "$WITH_JEDI" = true ]; then
            log "--download-only requested: all tarballs plus the mpas-bundle repo are in $SRC_DIR - nothing built."
            log "note: the JEDI component repositories are cloned by CMake at bundle configure time,"
            log "      so the build phase still needs network access."
        else
            log "--download-only requested: all tarballs are in $TARBALL_DIR - nothing built."
        fi
        exit 0
    fi

    run_stage "1-mpich"          "$STAMP_DIR/mpich.done"         build_mpich
    run_stage "2-zlib"           "$STAMP_DIR/zlib.done"          build_zlib
    run_stage "3-hdf5"           "$STAMP_DIR/hdf5.done"          build_hdf5
    run_stage "4-netcdf-c"       "$STAMP_DIR/netcdf-c.done"      build_netcdf_c
    run_stage "5-netcdf-fortran" "$STAMP_DIR/netcdf-fortran.done" build_netcdf_f
    run_stage "6-pnetcdf"        "$STAMP_DIR/pnetcdf.done"       build_pnetcdf
    run_stage "7-pio"            "$STAMP_DIR/pio.done"           build_pio
    if [ "$WITH_METIS" = true ]; then
        run_stage "8-metis"      "$STAMP_DIR/metis.done"         build_metis
    else
        log "[metis] skipped (--no-metis)"
    fi
    if [ "$WITH_WPS" = true ]; then
        run_stage "9-wps"        "$STAMP_DIR/wps-${WPS_VERSION}.done" build_wps
    else
        log "[wps] skipped (--no-wps; real-data runs need ungrib, it will be built on demand)"
    fi

    # The MPAS-dependent stamps carry the release (and precision) so that an
    # --update to a new release rebuilds exactly these stages while the already
    # built libraries above stay stamped
    run_stage "10-mpas-source"  "$STAMP_DIR/mpas-source-${MPAS_VERSION}.done"             build_mpas_source
    run_stage "11-mpas-cores"   "$STAMP_DIR/mpas-cores-${MPAS_VERSION}-${PRECISION}.done"  build_mpas_cores
    run_stage "12-rundir"      "$STAMP_DIR/rundir-${MPAS_VERSION}.done"                  build_rundir

    if [ "$WITH_GEOG" = true ] && [ -z "$GEOG_DIR_CLI" ] && [ ! -d "$PREFIX/geog/topo_gmted2010_30s" ]; then
        run_stage "13-geog"      "$STAMP_DIR/geog.done"           build_geog
    else
        [ -n "$GEOG_DATA_DIR" ] && log "[geog] using existing WPS_GEOG: $GEOG_DATA_DIR"
    fi

    if [ "$WITH_POST_TOOLS" = true ]; then
        run_stage "14-convert-mpas" "$STAMP_DIR/convert-mpas.done"  build_convert_mpas
    else
        log "[post] skipped (--no-post-tools; --post will build convert_mpas on demand)"
    fi

    if [ "$WITH_JEDI" = true ]; then
        run_stage "15-ecbuild"     "$STAMP_DIR/jedi-ecbuild.done"     build_ecbuild
        run_stage "16-expat"       "$STAMP_DIR/jedi-expat.done"       build_expat
        run_stage "17-udunits"     "$STAMP_DIR/jedi-udunits.done"     build_udunits
        run_stage "18-gsl-lite"    "$STAMP_DIR/jedi-gsl-lite.done"    build_gsl_lite
        run_stage "19-eigen"       "$STAMP_DIR/jedi-eigen.done"       build_eigen
        run_stage "20-netcdf-cxx4" "$STAMP_DIR/jedi-netcdf-cxx4.done" build_netcdf_cxx
        run_stage "21-lapack"      "$STAMP_DIR/jedi-lapack.done"      build_lapack
        run_stage "22-boost"       "$STAMP_DIR/jedi-boost.done"       build_boost
        if [ "$WITH_ESMF" = true ]; then
            run_stage "23-esmf"    "$STAMP_DIR/jedi-esmf.done"        build_esmf
        else
            log "[esmf] skipped (optional for MPAS-JEDI; enable with --with-esmf)"
        fi
        run_stage "24-mpas-jedi"   "$STAMP_DIR/jedi-mpas-jedi-${BUNDLE_VERSION}-${PRECISION}.done" build_mpas_jedi
        write_mpas_jedi_env
    fi

    import_run_dirs
    write_state
    cleanup_tarballs
    write_env_file
    install_self_copy
    print_summary
}

# run when executed; when sourced (unit tests), only the functions are loaded
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
