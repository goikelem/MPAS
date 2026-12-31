#!/usr/bin/env bash
#===============================================================================
#
#  install_mpas.sh - MPAS-Atmosphere end-to-end toolkit
#
#  v3.1.0: one script, four phases:
#
#      install -> domain -> data (GFS) -> run -> post-processing
#
#  INSTALL PHASE (default; the phases below require a completed install):
#  Downloads and builds MPAS-Atmosphere v8.4.2 and its complete dependency
#  stack from source, into a single user-owned prefix ($HOME/mpas by default).
#
#  The build order follows the MPAS-Atmosphere User's Guide v8.4.2:
#
#    Ch.2 "Quick Start Guide":
#        1. MPI implementation (MPICH)          -> Guide Sec. 3.1
#        2. serial netCDF (C + Fortran)         -> Guide Sec. 3.2.1
#        3. parallel-netCDF (PnetCDF)           -> Guide Sec. 3.2.2
#        4. Parallel I/O (PIO 2.x)              -> Guide Sec. 3.2.3
#        5. (optional) METIS                    -> Guide Sec. 4.1
#        6. MPAS-Model source                   -> https://mpas-dev.github.io/
#        7. init_atmosphere + atmosphere cores  -> Guide Sec. 3.3
#
#    All libraries are compiled with the SAME gcc/gfortran toolchain, as
#    required by Guide Sec. 3.1 ("All libraries must be compiled with the
#    same compilers that will be used to build MPAS"), and the NETCDF,
#    PNETCDF and PIO environment variables are set to the install prefix
#    before MPAS is compiled.
#
#    PIO 2.x is built with -DPIO_ENABLE_TIMING=OFF and MPAS with
#    USE_PIO2=true, exactly as instructed by Guide Sec. 3.2.3 / 3.3.
#
#  CLI SHIM: after every run the toolkit copies itself to
#  $PREFIX/src/install_mpas.sh and creates a softlink $PREFIX/run/mpas
#  (plus $PREFIX/bin/mpas when that directory exists), so all phases can be
#  driven from the run directory. The copy is snapshotted at startup too
#  (before any build stage runs), so running the script from inside the
#  bundle build directory - which is wiped with rm -rf - cannot orphan the
#  shim at an older toolkit version:
#
#      cd $PREFIX/run
#      ./mpas --mkdomain conus --mesh x1.40962
#      ./mpas --getdata gfs --date 20261229 --cycle 00 --end 24 --step 6
#      ./mpas --run conus --tasks 4
#      ./mpas --post conus
#
#  DOMAIN PHASE (--mkdomain NAME --mesh MESH):
#    Creates the case directory $PREFIX/run/NAME with namelist/streams
#    templates, stream_list files, physics lookup tables and executable
#    links; patches config_mesh_name in the namelists; and resolves the
#    MPAS static file (and graph.info) either from --static FILE, from the
#    $PREFIX/static cache, or by downloading the requested mesh from the
#    NCAR mesh library (https://www2.mmm.ucar.edu/projects/mpas/ -
#    atmosphere_meshes/x1.<N>.tar.gz and x1.<N>_static.tar.gz) when
#    --mesh x1.<N> is given. The static file is linked under the exact
#    filename that streams.init_atmosphere expects.
#    --geog DIR records the WPS_GEOG static-data location inside the case
#    for users who generate their own static fields with geogrid.
#
#  DATA PHASE (--getdata gfs --date YYYYMMDD --cycle HH --end H --step H):
#    Downloads GFS 0.25-degree pgrb2 GRIB2 forecast files from NOMADS into
#    $PREFIX/data/gfs/gfs.<date>/<cycle>/ (shared cache, skipped when the
#    file is already present), links them as GRIBFILE.AAA, GRIBFILE.AAB, ...
#    into the target case directory (--domain NAME, or the case directory
#    the command is run from), writes a namelist.wps, and - when the WPS
#    ungrib build is installed - runs ungrib.exe with Vtable.GFS to produce
#    FILE:YYYY-MM-DD_HH intermediate files for init_atmosphere.
#
#  RUN PHASE (--run [NAME] [--tasks N]):
#    Inside the case directory: runs init_atmosphere_model (serial), then
#    atmosphere_model under "mpirun -n N". When N > 1 and graph.info is
#    available, a missing graph.info.part.N decomposition is generated with
#    gpmetis (-minconn -contig -niter=200, Guide Sec. 4.1); without a
#    decomposition the run falls back to a single task with a warning.
#
#  POST-PROCESSING PHASE (--post [NAME]):
#    Quick-look of the newest output.*.nc (file listing + ncdump header)
#    plus conversion to a regular lat/lon grid with convert_mpas when that
#    binary was built by the install phase (writes latlon.nc in the case
#    directory; the default target grid is global 0.5 degrees and can be
#    customized with target_domain / include_fields / exclude_fields files).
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
#    netCDF-C++ 4.3.1, LAPACK 3.12.1, Boost 1.84.0 and Qhull 8.0.2 (atlas
#    0.35+ links the imported targets Qhull::qhullcpp / Qhull::qhull_r, which
#    distro and conda Qhull packages do not export), plus optionally
#    ESMF 8.8.0 (--with-esmf, optional MPAS-JEDI interface; the installer
#    patches -lgfortran into esmf.mk's ESMF_F90LINKLIBS, because esmf.mk omits
#    the Fortran runtime and C++-driven links of the static libesmf.a then fail
#    with "undefined reference to '_gfortran_string_scan@@GFORTRAN_8'" /
#    "DSO missing from command line"). Requires git,
#    cmake >= 3.23, bison and flex (eckit SQL parser), ~10 GB extra disk;
#    the bundle build takes ~2-4 hours.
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
#    The installed release is recorded in $PREFIX/.mpas-release; redundant
#    installs of the same release and downgrade attempts are refused with
#    guidance unless --force is passed.
#
#  Stack versions (editable in the VERSIONS block below):
#    MPICH 4.2.3 | zlib 1.3.1 | HDF5 1.14.5 | netCDF-C 4.9.2
#    netCDF-Fortran 4.6.1 | PnetCDF 1.12.3 | PIO pio2_6_5 | METIS 5.1.0
#    WPS 4.7.0 (ungrib; CMake build with bundled zlib/png/jasper under
#               $PREFIX/wps/grib2 - no WRF build required)
#    convert_mpas (github.com/mgduda/convert_mpas; post-processing converter)
#    MPAS-Model 8.4.2 | MPAS-Data 8.2 (WRF physics lookup tables)
#    [--jedi] mpas-bundle 4.0.1 | ecbuild 3.7.2 | expat 2.6.4
#             udunits 2.2.28 | gsl-lite 0.37.0 | Eigen 3.4.0
#             netCDF-C++ 4.3.1 | LAPACK 3.12.1 | Boost 1.84.0
#             Qhull 8.0.2 | [ESMF 8.8.0]
#
#  Requirements:  gcc >= 9, gfortran >= 9, make, cmake >= 3.10
#                 (>= 3.20 for the WPS ungrib build, >= 3.23 with --jedi),
#                 curl or wget, tar/xz, git (convert_mpas and --jedi),
#                 python3 (optional; ioda tools with --jedi), ~6 GB free disk
#                 (+ ~10 GB with --jedi), 30-120 minutes
#                 (+ ~2-4 hours with --jedi). No root privileges needed.
#
#  Usage:
#    ./install_mpas.sh [options]                  # build the default release
#    ./install_mpas.sh --list                     # show available releases
#    ./install_mpas.sh --install current          # install the newest release
#    ./install_mpas.sh --update --allyes          # update an existing install
#    ./install_mpas.sh --jedi --with-esmf         # + MPAS-JEDI data assimilation
#
#    Toolkit phases (after the install; one phase per invocation):
#    ./install_mpas.sh --mkdomain conus --mesh x1.40962   # create a case
#    ./mpas --getdata gfs --date 20261229 --cycle 00 --end 24 --step 6
#    ./mpas --run conus --tasks 4
#    ./mpas --post conus
#
#  Options - toolkit phases (one phase per invocation):
#    --mkdomain NAME    create the case directory $PREFIX/run/NAME; a path
#                       like mpas/run/ is tolerated and reduced to its
#                       basename; combine with --mesh / --static / --geog
#    --mesh MESH        mesh id, e.g. x1.40962: downloads graph.info and the
#                       static file from the NCAR mesh library when needed
#    --static FILE      use this existing static file in the case instead
#    --geog DIR         record the WPS_GEOG static-data location in the case
#    --getdata gfs      download GFS GRIB2 (0.25 deg pgrb2) from NOMADS
#    --date YYYYMMDD    GFS cycle date for --getdata
#    --cycle HH         GFS cycle: 00 | 06 | 12 | 18
#    --end HOURS        last forecast hour to fetch   [default: 24]
#    --step HOURS       forecast-hour increment       [default: 6]
#    --domain NAME      target case for --getdata (default: the case dir the
#                       command runs in, else cache-only)
#    --run [NAME]       run init_atmosphere_model + atmosphere_model
#    --post [NAME]      quick-look + convert_mpas lat/lon conversion
#    --tasks N          MPI tasks for --run            [default: min(cores,8)]
#
#  Options - build targets and variants:
#    --prefix DIR       install everything under DIR      [default: $HOME/mpas]
#    --homedir DIR      alias of --prefix
#    --jobs N           parallel build jobs               [default: all cores]
#    --mpas-version V   MPAS tag to build (no leading v)  [default: 8.4.2]
#    --precision P      MPAS real kind: single|double     [default: double]
#    --no-metis         skip the optional METIS package
#    --no-wps           skip the WPS ungrib build (post-processing stays)
#    --no-convert       skip the convert_mpas build (WPS stays)
#    --jedi             also build MPAS-JEDI via the JCSDA mpas-bundle
#    --bundle-tag V     mpas-bundle tag to build         [default: 4.0.1]
#    --with-esmf        also build ESMF for the --jedi MPAS (optional)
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
#    --debug             shell xtrace plus a configuration dump
#    --version           print the installer version
#    --flags             compact one-line list of all flags
#    --help              show this help
#
#  After a successful run:
#    source $PREFIX/mpas-env.sh   # sets PATH, NETCDF, PNETCDF, PIO
#    run directory:               $PREFIX/run  (shim: ./mpas <phase> ...)
#    ungrib binary:               $PREFIX/wps/bin/ungrib.exe (Vtable.GFS in
#                                 $PREFIX/share/wps/Variable_Tables/)
#    GFS cache:                   $PREFIX/data/gfs/gfs.<date>/<cycle>/
#    mesh/static cache:           $PREFIX/static/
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
WPS_VERSION=4.7.0             # WPS tag; ungrib built via CMake (>= 3.20) with
                              # bundled zlib/png/jasper (USE_WRF=OFF)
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
QHULL_VERSION=8.0.2           # atlas 0.35+ (TESSELATION) links the imported
                              # targets Qhull::qhullcpp and Qhull::qhull_r;
                              # distro/conda Qhull is built shared-only and
                              # does NOT export Qhull::qhullcpp, so Qhull is
                              # built here (see build_qhull)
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
WPS_URLS=(
    "https://github.com/wrf-model/WPS/archive/refs/tags/v${WPS_VERSION}.tar.gz"
)
# NCAR MPAS mesh library: mesh + static tarballs per mesh id (x1.<N>)
# https://www2.mmm.ucar.edu/projects/mpas/site/downloads/meshes.html
MPAS_MESH_URL_BASE="https://www2.mmm.ucar.edu/projects/mpas/atmosphere_meshes"
# NOMADS GFS 0.25-degree pgrb2 GRIB2 (full URLs built at fetch time):
#   $GFS_URL_BASE/gfs.<YYYYMMDD>/<HH>/atmos/gfs.t<HH>z.pgrb2.0p25.f<FFF>
GFS_URL_BASE="https://nomads.ncep.noaa.gov/pub/data/nccf/com/gfs/prod"
# convert_mpas post-processing converter (cloned with git in build_convert_mpas)
CONVERT_MPAS_GIT="https://github.com/mgduda/convert_mpas.git"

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
QHULL_URLS=(
    "https://github.com/qhull/qhull/archive/refs/tags/v${QHULL_VERSION}.tar.gz"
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
WITH_CONVERT=true
WITH_JEDI=false
WITH_ESMF=false
BUNDLE_TAG_CLI=""
DOWNLOAD_ONLY=false
URL_CHECK=false
FORCE=false

# ---- toolkit phases: install -> domain -> data (GFS) -> run -> post-processing
DOMAIN_NAME=""
DOMAIN_MODE=false
GETDATA_MODE=false
RUN_MODE=false
POST_MODE=false
MESH_NAME=""
STATIC_FILE=""
GEOG_DIR=""
GETDATA_SOURCE=""
GFS_DATE=""
GFS_CYCLE=""
GFS_END=""
GFS_STEP=""
TASKS=0
DOMAIN_DIR=""

# ---- MPAS release management -----
SCRIPT_VERSION="3.1.7"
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

# A "{ ...; } || handler" group runs with errexit DISABLED, so a failed
# configure/make would be ignored. Build steps therefore run in a ( set -e )
# subshell between these two helpers, which also keeps cd/export from leaking.
begin_logged() { set +e; trap - ERR; }
check_logged() {   # check_logged <message> <logfile>, directly after the ( )
    local rc=$?
    set -e
    trap 'on_err $?' ERR
    [ "$rc" -eq 0 ] || fail_with_log "$1" "$2"
}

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
    tags=$(printf '%s\n' "$tags" | grep -E '^[0-9]+(\.[0-9]+)+$' | sort -uV)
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
    local tags
    tags=$(fetch_remote_tags) || return 1
    grep -qx "$1" <<<"$tags"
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
    echo "install_mpas.sh $SCRIPT_VERSION - MPAS-Atmosphere end-to-end installer"
    echo "release-management capabilities"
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

  toolkit phases (one phase per invocation):
    --mkdomain NAME         create case $PREFIX/run/NAME (a path is
                            tolerated and reduced to its basename)
    --mesh MESH             mesh id x1.<N>: fetch graph.info + static file
                            from the NCAR mesh library when needed
    --static FILE           use an existing static file in the case
    --geog DIR              record the WPS_GEOG static-data location
    --getdata gfs           download GFS GRIB2 (0.25 deg pgrb2) from NOMADS
    --date YYYYMMDD         --cycle HH --end HOURS --step HOURS (GFS controls)
    --domain NAME           target case for --getdata
    --run [NAME]            init_atmosphere_model + atmosphere_model
    --post [NAME]           quick-look + convert_mpas lat/lon conversion
    --tasks N               MPI tasks for --run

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
    --no-wps                skip the WPS ungrib build
    --no-convert            skip the convert_mpas build
    --jedi                  also build MPAS-JEDI via the JCSDA mpas-bundle
    --bundle-tag V          mpas-bundle tag [4.0.1]
    --with-esmf             also build ESMF (requires --jedi)
    --import DIR            import an existing MPAS run directory after the
                            build into $PREFIX/run/<name> (repeatable)

  information / maintenance:
    --download-only         fetch all packages, build nothing (alias: --nounpack)
    --url-check             verify every download URL, then exit
    --allyes                answer yes to all prompts (automated installs)
    --debug                 shell trace + configuration dump
    --version               print the installer version
    --flags                 this list (--help shows the full guide)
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
        --no-metis)      WITH_METIS=false; shift ;;
        --jedi)          WITH_JEDI=true; shift ;;
        --with-esmf)     WITH_ESMF=true; shift ;;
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
        --continue)      CONTINUE=true; shift ;;
        --repodir)
            take_value "$@" || die "--repodir requires a directory argument"
            REPO_DIR="$2"; shift 2 ;;
        --import)
            take_value "$@" || die "--import requires the path of an existing MPAS run directory"
            IMPORT_DIRS+=("$2"); shift 2 ;;
        --nolocal)       NOLOCAL=true; shift ;;
        --nounpack)      DOWNLOAD_ONLY=true; shift ;;
        --savepkgs)      SAVEPKGS=true; shift ;;
        --proxy)
            take_value "$@" || die "--proxy requires an argument, e.g. --proxy 192.168.1.10:3128 or --proxy user:pass@host:3128"
            PROXY_ARG="$2"; shift 2 ;;
        --curl)          FORCE_CURL=true; shift ;;
        --wget)          FORCE_WGET=true; shift ;;
        --allyes)        ALLYES=true; shift ;;
        --debug)         DEBUG=true; shift ;;
        --scour)         SCOUR=true; shift ;;
        --norefresh)     NOREFRESH=true; shift ;;
        --download-only) DOWNLOAD_ONLY=true; shift ;;
        --url-check)     URL_CHECK=true; shift ;;
        --force)         FORCE=true; shift ;;
        --mkdomain)
            take_value "$@" || die "--mkdomain requires a domain name argument (e.g. --mkdomain conus)"
            DOMAIN_NAME="$2"; DOMAIN_MODE=true; shift 2 ;;
        --mesh)
            take_value "$@" || die "--mesh requires a mesh id argument (e.g. --mesh x1.40962)"
            MESH_NAME="$2"; shift 2 ;;
        --static)
            take_value "$@" || die "--static requires a file argument (path to an existing static file)"
            STATIC_FILE="$2"; shift 2 ;;
        --geog)
            take_value "$@" || die "--geog requires a directory argument (path to WPS_GEOG static data)"
            GEOG_DIR="$2"; shift 2 ;;
        --getdata)
            take_value "$@" || die "--getdata requires a source argument - currently supported: --getdata gfs"
            GETDATA_SOURCE="$2"; GETDATA_MODE=true; shift 2 ;;
        --date)
            take_value "$@" || die "--date requires a YYYYMMDD argument"
            GFS_DATE="$2"; shift 2 ;;
        --cycle)
            take_value "$@" || die "--cycle requires HH (00, 06, 12 or 18)"
            GFS_CYCLE="$2"; shift 2 ;;
        --end)
            take_value "$@" || die "--end requires the last forecast hour (e.g. --end 24)"
            GFS_END="$2"; shift 2 ;;
        --step)
            take_value "$@" || die "--step requires the forecast-hour increment (e.g. --step 6)"
            GFS_STEP="$2"; shift 2 ;;
        --domain)
            take_value "$@" || die "--domain requires a case name argument"
            DOMAIN_NAME="$2"; shift 2 ;;
        --run)
            RUN_MODE=true
            if take_value "$@"; then DOMAIN_NAME="$2"; shift 2; else shift; fi ;;
        --post)
            POST_MODE=true
            if take_value "$@"; then DOMAIN_NAME="$2"; shift 2; else shift; fi ;;
        --tasks)
            take_value "$@" || die "--tasks requires an integer argument"
            TASKS="$2"; shift 2 ;;
        --no-wps)        WITH_WPS=false; shift ;;
        --no-convert)    WITH_CONVERT=false; shift ;;
        --version)       print_version ;;
        --flags)         print_flags ;;
        -h|--help)       usage ;;
        *) die "unexpected argument: '$1' - no positional arguments are accepted.
   toolkit phases:  --mkdomain NAME | --getdata gfs | --run [NAME] | --post [NAME]
   directories:     --prefix DIR | --domain NAME   (see --help)" ;;
    esac
done

# run through the ./mpas shim: use the prefix the shim lives in
_self=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || true)
if [ "$PREFIX" = "$HOME/mpas" ] && [ -z "${MPAS_PREFIX:-}" ] \
   && [ "${_self%/src/install_mpas.sh}" != "$_self" ] \
   && [ -f "${_self%/src/install_mpas.sh}/.mpas-release" ]; then
    PREFIX="${_self%/src/install_mpas.sh}"
fi

# normalize prefix to an absolute path (default $HOME/mpas is already absolute)
case "$PREFIX" in
    /*) ;;
    *)  PREFIX="$PWD/$PREFIX" ;;
esac

case "$JOBS" in
    ''|*[!0-9]*) die "--jobs / JOBS must be a positive integer (got: '$JOBS')" ;;
esac

# ---- toolkit phase validation -------------------------------------------------
# accepts a bare name or a path; reduces a path to its basename and strips
# trailing slashes, e.g. 'mpas/run/' -> 'run'
normalize_domain_name() {
    local d="$1"
    d="${d%/}"
    d="${d##*/}"
    printf '%s' "$d"
}

n_phase_args=0
[ "$DOMAIN_MODE" = true ] && n_phase_args=$((n_phase_args+1))
[ "$GETDATA_MODE" = true ] && n_phase_args=$((n_phase_args+1))
[ "$RUN_MODE" = true ] && n_phase_args=$((n_phase_args+1))
[ "$POST_MODE" = true ] && n_phase_args=$((n_phase_args+1))
if [ "$n_phase_args" -gt 1 ]; then
    die "--mkdomain, --getdata, --run and --post are separate phases - run one per invocation (order: install -> domain -> data -> run -> post)"
fi

if [ "$DOMAIN_MODE" = true ]; then
    if printf '%s' "$DOMAIN_NAME" | grep -q '/'; then
        _norm=$(normalize_domain_name "$DOMAIN_NAME")
        log "note: reducing domain path '$DOMAIN_NAME' to domain name '$_norm'"
        DOMAIN_NAME="$_norm"
    fi
    if [ -z "$DOMAIN_NAME" ]; then
        die "--mkdomain: empty domain name (it is a case label like 'conus', not a path - cases live under \$PREFIX/run/<name>)"
    fi
    case "$DOMAIN_NAME" in
        *[!A-Za-z0-9._-]*)
            die "domain name '$DOMAIN_NAME' may only contain letters, digits, dot, dash, underscore (it is a case label, not a path - cases live under \$PREFIX/run/<name>)" ;;
    esac
fi

if [ -n "$MESH_NAME" ] && [ "$DOMAIN_MODE" = false ]; then
    die "--mesh is used together with --mkdomain (e.g. --mkdomain conus --mesh x1.40962)"
fi
if [ -n "$MESH_NAME" ]; then
    case "$MESH_NAME" in
        x1.[0-9]*) ;;
        *) die "--mesh: expected a mesh id like x1.40962 (got: '$MESH_NAME')" ;;
    esac
fi
if [ -n "$STATIC_FILE" ]; then
    if [ ! -f "$STATIC_FILE" ]; then
        die "--static: file not found: $STATIC_FILE"
    fi
    STATIC_FILE=$(cd "$(dirname "$STATIC_FILE")" && pwd)/$(basename "$STATIC_FILE")
fi
if [ -n "$GEOG_DIR" ]; then
    if [ ! -d "$GEOG_DIR" ]; then
        die "--geog: directory not found: $GEOG_DIR"
    fi
fi

if [ "$GETDATA_MODE" = true ]; then
    case "$GETDATA_SOURCE" in
        gfs) ;;
        *) die "--getdata: unsupported source '$GETDATA_SOURCE' (currently supported: gfs)" ;;
    esac
    if ! printf '%s' "$GFS_DATE" | grep -qE '^[0-9]{8}$'; then
        die "--getdata gfs requires --date YYYYMMDD (got: '$GFS_DATE')"
    fi
    case "$GFS_CYCLE" in
        00|06|12|18) ;;
        *) die "--cycle must be 00, 06, 12 or 18 (got: '$GFS_CYCLE')" ;;
    esac
    case "$GFS_END" in ''|*[!0-9]*) GFS_END=24 ;; esac
    case "$GFS_STEP" in ''|*[!0-9]*) GFS_STEP=6 ;; esac
    if [ "$GFS_END" -gt 240 ]; then
        die "--end must be <= 240 (GFS forecast length)"
    fi
    if [ "$GFS_STEP" -lt 1 ]; then
        die "--step must be >= 1"
    fi
    if [ $((GFS_END % GFS_STEP)) -ne 0 ]; then
        die "--end must be a multiple of --step (e.g. --end 24 --step 6)"
    fi
fi

case "$TASKS" in
    ''|*[!0-9]*) die "--tasks must be a positive integer (got: '$TASKS')" ;;
esac

# a leading 'v' in a requested version is tolerated (tags are v-prefixed)
[ -n "$MPAS_VER_CLI" ] && MPAS_VERSION="${MPAS_VER_CLI#[vV]}"
[ -n "$BUNDLE_TAG_CLI" ] && BUNDLE_VERSION="$BUNDLE_TAG_CLI"

# toolkit phases use the installed release, not the script default
if [ -z "$MPAS_VER_CLI" ] && [ -f "$PREFIX/.mpas-release" ] \
   && [ "$DOMAIN_MODE$GETDATA_MODE$RUN_MODE$POST_MODE" != falsefalsefalsefalse ]; then
    MPAS_VERSION=$(head -n 1 "$PREFIX/.mpas-release")
fi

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
        "mpas-mesh-x1.40962|${MPAS_MESH_URL_BASE}/x1.40962.tar.gz" \
        "mpas-static-x1.40962|${MPAS_MESH_URL_BASE}/x1.40962_static.tar.gz" \
        "gfs-nomads|$GFS_URL_BASE/gfs.$(date -u -d '-1 day' '+%Y%m%d')/00/atmos/gfs.t00z.pgrb2.0p25.f000" \
        "mpas|https://github.com/MPAS-Dev/MPAS-Model/archive/refs/tags/v${MPAS_VERSION}.tar.gz" \
        "mpas-data|${MPAS_DATA_URLS[0]}"; do
        if check_url "${entry%%|*}" "${entry#*|}"; then n_ok=$((n_ok+1)); else n_fail=$((n_fail+1)); fi
    done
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
            "qhull|${QHULL_URLS[0]}" \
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
    log "URL check complete: $n_ok OK, $n_fail failed"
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
    mkdir -p "$STAMP_DIR" "$SRC_DIR" "$TARBALL_DIR" "$LOG_DIR"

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
    if [ "$WITH_CONVERT" = true ]; then
        log "post-processing   : convert_mpas + quick-look"
    else
        log "post-processing   : quick-look only (--no-convert)"
    fi
    if [ -n "$GEOG_DIR" ]; then
        log "WPS_GEOG data     : $GEOG_DIR"
    else
        log "WPS_GEOG data     : none (pass --geog to enable static-file generation)"
    fi
    if [ "$DOMAIN_MODE" = true ]; then
        log "phase             : create domain '$DOMAIN_NAME' (mesh: ${MESH_NAME:-none}, static: ${STATIC_FILE:+provided})"
    elif [ "$GETDATA_MODE" = true ]; then
        log "phase             : download $GETDATA_SOURCE data (date $GFS_DATE cycle ${GFS_CYCLE}Z, f000-f$GFS_END step $GFS_STEP)"
    elif [ "$RUN_MODE" = true ]; then
        log "phase             : run case (${DOMAIN_NAME:-auto-detect from cwd}, tasks: ${TASKS:-auto})"
    elif [ "$POST_MODE" = true ]; then
        log "phase             : post-processing (${DOMAIN_NAME:-auto-detect from cwd})"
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

    # a conda env leaks into every find_package (PATH-derived prefixes are
    # searched) and into the link environment (LD_LIBRARY_PATH shadows this
    # prefix's BLAS/LAPACK/libgomp). The --jedi build pins Qhull_DIR to the
    # prefix's own Qhull and resets LD_LIBRARY_PATH, so it survives one, but
    # warn so unrelated leakage is not mistaken for a script fault.
    if [ "$WITH_JEDI" = true ] && [ -n "${CONDA_PREFIX:-}" ]; then
        warn "conda environment detected ($CONDA_PREFIX): its packages may shadow $PREFIX during the --jedi build - the Qhull pin and LD_LIBRARY_PATH reset below guard the known cases"
    fi

    # rough disk budget (MPAS prints per-package space needs; we warn early)
    if command -v df >/dev/null 2>&1; then
        avail_kb=$(df -P "$PREFIX" 2>/dev/null | awk 'NR==2{print $4}' || echo "")
        case "$avail_kb" in ''|*[!0-9]*) avail_kb="" ;; esac
        if [ -n "$avail_kb" ]; then
            need_gb=6
            [ "$WITH_JEDI" = true ] && need_gb=15
            if [ "$avail_kb" -lt $((need_gb * 1024 * 1024)) ]; then
                warn "only ~$((avail_kb/1024/1024)) GB free under $PREFIX; this install needs roughly $need_gb GB (tarballs + build trees)"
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
        log "  TARBALL_DIR=$TARBALL_DIR STAMP_DIR=$STAMP_DIR"
    fi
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

    if [ "$WITH_WPS" = true ]; then
        if [ "$cmake_major" -lt 320 ]; then
            die "cmake >= 3.20 is required for the WPS $WPS_VERSION CMake build (ungrib); found: $(cmake --version 2>/dev/null | head -1 || echo 'unknown') - upgrade cmake or pass --no-wps"
        fi
        log "WPS ungrib        : v$WPS_VERSION (CMake build, bundled GRIB2 libs)"
    fi
    if [ "$WITH_CONVERT" = true ]; then
        command -v git >/dev/null 2>&1 || die "git is required to clone convert_mpas (post-processing) - or pass --no-convert"
        log "post-processing   : convert_mpas (mgduda/convert_mpas)"
    fi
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
        curl) curl -fL --connect-timeout 30 --retry 4 --retry-delay 5 --max-time 1800 -o "$out.part" "$url" || rc=$? ;;
        wget) wget -q -T 30 -t 4 -O "$out.part" "$url" || rc=$? ;;
    esac
    if [ "$rc" -ne 0 ]; then
        # never leave a partial file behind: it would be picked up as a
        # "cached" tarball by the next run and break the unpack stage
        rm -f "$out.part"
        return 1
    fi
    mv -f "$out.part" "$out"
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
            exit 0
        fi
        log "resuming the partial installation of v$MPAS_VERSION from the existing build stamps"
    fi
}

confirm_plan() {
    # MPAS "Is this OK by you?" prompt before anything is downloaded;
    # skipped with --allyes or in non-interactive sessions
    local METIS_NOTE="yes" JEDI_NOTE="no" IMPORT_NOTE="none"
    [ "$WITH_METIS" = false ] && METIS_NOTE="no"
    [ "$WITH_JEDI" = true ] && JEDI_NOTE="yes (mpas-bundle $BUNDLE_VERSION)"
    [ -n "${IMPORT_DIRS[*]:-}" ] && IMPORT_NOTE="${IMPORT_DIRS[*]}"
    local SPACE_NOTE="~6 GB" TIME_NOTE="30-120 minutes"
    [ "$WITH_JEDI" = true ] && SPACE_NOTE="~15 GB" && TIME_NOTE="2-4 hours"
    echo
    log "------------------------------------------------------------------------------"
    log "release to install : v$MPAS_VERSION ($PRECISION precision)"
    log "prefix             : $PREFIX"
    log "optional components: METIS=$METIS_NOTE  MPAS-JEDI=$JEDI_NOTE  ESMF=$WITH_ESMF"
    log "toolkit extras     : WPS-ungrib=$([ "$WITH_WPS" = true ] && echo yes || echo no)  convert_mpas=$([ "$WITH_CONVERT" = true ] && echo yes || echo no)"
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
    rm -f "$TARBALL_DIR"/*
    log "removed the cached tarballs (freed ~$((size_kb/1024)) MB) - pass --savepkgs to keep them next time"
}

write_state() {
    # record the installed release 
    {
        echo "$MPAS_VERSION"
        echo "precision: $PRECISION"
        echo "jedi: $([ "$WITH_JEDI" = true ] && printf '%s' "$BUNDLE_VERSION" || printf 'none')"
        echo "metis: $WITH_METIS"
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
    begin_logged
    ( set -e
        export CC=gcc CXX=g++ FC=gfortran F77=gfortran
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "MPICH build failed" "$LOG"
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
    begin_logged
    ( set -e
        export CC=gcc
        export CPPFLAGS="-I$PREFIX/include"
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "zlib build failed" "$LOG"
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
    begin_logged
    ( set -e
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc FC=mpifort
        export CPPFLAGS="-I$PREFIX/include"
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        # parallel HDF5: MPAS-JEDI (oops) requires a parallel netCDF
        ./configure --prefix="$PREFIX" --enable-fortran --enable-parallel
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "HDF5 build failed" "$LOG"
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
    begin_logged
    ( set -e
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
    ) >>"$LOG" 2>&1
    check_logged "netCDF-C build failed" "$LOG"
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
    begin_logged
    ( set -e
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc FC=mpifort F77=mpifort
        export CPPFLAGS="-I$PREFIX/include"
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "netCDF-Fortran build failed" "$LOG"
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
    begin_logged
    ( set -e
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc CXX=mpicxx FC=mpifort F77=mpifort
        cd "$srcdir"
        # position-independent code: MPAS-JEDI links libpnetcdf.a into libsmiol.so
        ./configure --prefix="$PREFIX" --with-pic
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "PnetCDF build failed" "$LOG"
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
    begin_logged
    ( set -e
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
    ) >>"$LOG" 2>&1
    check_logged "PIO build failed" "$LOG"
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
    begin_logged
    ( set -e
        export CC=gcc
        cd "$srcdir"
        make config prefix="$PREFIX" cc=gcc
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "METIS build failed" "$LOG"
}

#--------------------------- 8b. WPS ungrib (optional) -------------------------
fetch_wps()    { fetch_any "$TARBALL_DIR/WPS-${WPS_VERSION}.tar.gz" "${WPS_URLS[@]}"; }

build_wps() {
    local LOG="$LOG_DIR/wps.log"
    local tb="$TARBALL_DIR/WPS-${WPS_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/WPS-${WPS_VERSION}"
    log "[wps] cmake configure + build of ungrib (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        export CC=gcc CXX=g++ FC=gfortran
        cd "$srcdir"
        # WPS 4.7.0 bug 1: CMakeLists.txt line 151 crashes with "string
        # sub-command REPLACE requires at least four arguments" when
        # WPS_DEFINITIONS is empty (it is only set by toolchain files).
        # Quote the input (upstream robustness); the actual fix is supplying
        # the classic Linux/gfortran definitions via -DWPS_DEFINITIONS below,
        # which the CMake build needs anyway (it adds no IO defines itself).
        sed -i 's|WPS_DEFINITIONS_LIST \${WPS_DEFINITIONS} )|WPS_DEFINITIONS_LIST "\${WPS_DEFINITIONS}" )|' CMakeLists.txt
        rm -rf build && mkdir -p build
        # WPS 4.7.0 bug 2: the g2 library's Jasper/PNG/ZLIB dependency block is
        # commented out upstream, but CMake globally defines USE_JPEG2000 and
        # USE_PNG - so g2's C sources (dec_jpeg2000.c, dec_png.c, enc_*.c)
        # need the bundled include dir on the C path ("jasper/jasper.h: No
        # such file or directory" otherwise). The executables already link
        # Jasper::Jasper / PNG::PNG / ZLIB::ZLIB, so only the compile-time
        # include path is missing.
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX/wps" \
            -DUSE_WRF=OFF \
            -DUSE_MPI=OFF \
            -DUSE_OPENMP=OFF \
            -DBUILD_EXTERNALS=ON \
            -DWPS_DEFINITIONS="-D_UNDERSCORE -DBYTESWAP -DLINUX -DIO_NETCDF -DIO_BINARY -DIO_GRIB1 -DBIT32" \
            -DCMAKE_C_FLAGS="-I$PREFIX/wps/grib2/include"
    ) >>"$LOG" 2>&1
    check_logged "WPS configure failed" "$LOG"
    begin_logged
    ( set -e
        cd "$srcdir"
        cmake --build build -j"$JOBS"
    ) >>"$LOG" 2>&1
    check_logged "WPS ungrib compile failed" "$LOG"
    begin_logged
    ( set -e
        cd "$srcdir"
        cmake --install build
    ) >>"$LOG" 2>&1
    check_logged "WPS install failed" "$LOG"

    # Vtables for ungrib (Vtable.GFS is linked into cases by --getdata)
    mkdir -p "$PREFIX/share/wps"
    if [ -d "$srcdir/ungrib/Variable_Tables" ]; then
        cp -f "$srcdir/ungrib/Variable_Tables/"Vtable.* "$PREFIX/share/wps/"
    fi
    # convenience links on PATH (CMake installs <name> plus a <name>.exe symlink)
    local exe
    for exe in ungrib g1print g2print pgu; do
        if [ ! -e "$PREFIX/bin/$exe.exe" ]; then
            if [ -e "$PREFIX/wps/bin/$exe.exe" ]; then
                ln -sfn "$PREFIX/wps/bin/$exe.exe" "$PREFIX/bin/$exe.exe"
            elif [ -e "$PREFIX/wps/bin/$exe" ]; then
                ln -sfn "$PREFIX/wps/bin/$exe" "$PREFIX/bin/$exe.exe"
            fi
        fi
    done
    if [ ! -e "$PREFIX/bin/ungrib.exe" ]; then
        die "WPS build finished but ungrib was not installed in $PREFIX/wps/bin (see $LOG)"
    fi
    log "[wps] ungrib installed : $PREFIX/bin/ungrib.exe -> $PREFIX/wps/bin/"
    log "[wps] Vtables          : $PREFIX/share/wps/Vtable.GFS"
}

#--------------------------- 8c. convert_mpas (optional) -----------------------
build_convert_mpas() {
    local LOG="$LOG_DIR/convert-mpas.log"
    local srcdir="$SRC_DIR/convert_mpas"
    log "[convert-mpas] clone + make (log: $LOG)"
    rm -rf "$srcdir"
    begin_logged
    ( set -e
        export PATH="$PREFIX/bin:$PATH"   # nf-config / nc-config come from the netCDF builds
        export LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}"
        git clone --depth 1 "$CONVERT_MPAS_GIT" "$srcdir" || die "git clone of convert_mpas failed"
        cd "$srcdir"
        # the Makefile derives FC/FFLAGS/libs from nf-config / nc-config
        make -j"$JOBS"
        cp -f convert_mpas "$PREFIX/bin/convert_mpas"
    ) >>"$LOG" 2>&1
    check_logged "convert_mpas build failed" "$LOG"
    [ -x "$PREFIX/bin/convert_mpas" ] || die "convert_mpas binary missing after build (see $LOG)"
    log "[convert-mpas] installed: $PREFIX/bin/convert_mpas"
}

#--------------------------- toolkit phases ------------------------------------
# install -> domain -> data (GFS) -> run -> post-processing

snapshot_toolkit_copy() {
    # refresh $SRC_DIR/install_mpas.sh (the file the $PREFIX/run/mpas shim
    # points at) from the RUNNING script. Called at startup and again by
    # install_cli_shim: users occasionally park/run install_mpas.sh inside
    # $SRC_DIR/mpas-bundle-build, which build_mpas_jedi wipes with rm -rf -
    # bash then keeps executing from its open file descriptor while the
    # script's file is already gone, and a late-only copy would fail.
    local self target
    self="${BASH_SOURCE[0]}"
    self=$(readlink -f "$self" 2>/dev/null || printf '%s' "$self")
    [ -f "$self" ] || return 1
    mkdir -p "$SRC_DIR"
    target="$SRC_DIR/install_mpas.sh"
    if ! cmp -s "$self" "$target" 2>/dev/null; then
        cp -f "$self" "$target" || return 1
        chmod 755 "$target"
        log "toolkit copy refreshed: $target (source: $self)"
    fi
    return 0
}

install_cli_shim() {
    # expose the toolkit as `mpas` in the run directory (and $PREFIX/bin):
    #   cd $PREFIX/run && ./mpas --getdata gfs --date 20261229 --cycle 00 ...
    if ! snapshot_toolkit_copy; then
        if [ -f "$SRC_DIR/install_mpas.sh" ]; then
            # the running script's file is unreachable (e.g. deleted mid-run
            # by rm -rf of the bundle build dir) - keep the existing toolkit
            # copy so the shim stays functional, but say so
            warn "cli shim: the running script's file is unreachable (${BASH_SOURCE[0]}) - the shim keeps the existing $SRC_DIR/install_mpas.sh (its startup snapshot of the running version)"
        else
            warn "cli shim: cannot resolve this script's path (${BASH_SOURCE[0]}) and no toolkit copy exists in $SRC_DIR - run the script once from a stable location (e.g. \$HOME) to create the ./mpas shim"
            return 0
        fi
    fi
    mkdir -p "$PREFIX/run"
    ln -sfn ../src/install_mpas.sh "$PREFIX/run/mpas"
    if [ -d "$PREFIX/bin" ] && [ ! -e "$PREFIX/bin/mpas" ]; then
        ln -sfn ../src/install_mpas.sh "$PREFIX/bin/mpas"
    fi
    log "cli shim: $PREFIX/run/mpas -> ../src/install_mpas.sh"
}

mpas_source_tree() {
    # prints the installed MPAS source tree; dies with guidance when absent
    local src="$SRC_DIR/MPAS-Model-${MPAS_VERSION}"
    if [ -d "$src" ]; then
        printf '%s' "$src"
        return 0
    fi
    die "MPAS source tree not found at $src - run the install phase first (./install_mpas.sh with no phase flag)"
}

resolve_domain_dir() {
    # --domain NAME / phase domain name > basename of cwd when it is a case
    # directory under $PREFIX/run; prints the case directory or dies
    local name=""
    if [ -n "$DOMAIN_NAME" ]; then
        name="$DOMAIN_NAME"
    else
        case "$PWD" in
            "$PREFIX/run"/*) name="${PWD##*/}" ;;
        esac
    fi
    if [ -z "$name" ]; then
        die "no case specified - pass --domain NAME (or run the command from inside $PREFIX/run/<case>)"
    fi
    local dir="$PREFIX/run/$name"
    if [ ! -d "$dir" ]; then
        die "case directory not found: $dir - create it with: $0 --mkdomain $name --mesh x1.40962"
    fi
    printf '%s' "$dir"
}

gribfile_name() {
    # 1 -> GRIBFILE.AAA, 2 -> GRIBFILE.AAB, ... (link_grib.csh naming scheme:
    # three base-26 letters, zero-padded)
    local n=$(( $1 - 1 ))
    local letters="ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    printf 'GRIBFILE.%s%s%s' \
        "${letters:$(( n / 676 % 26 )):1}" \
        "${letters:$(( n / 26 % 26 )):1}" \
        "${letters:$(( n % 26 )):1}"
}

set_nml() {
    # set_nml <namelist> <key> <value>
    [ -f "$1" ] || return 0
    if grep -q "^[[:space:]]*$2[[:space:]]*=" "$1"; then
        sed -i "s|^\([[:space:]]*$2[[:space:]]*=\).*|\1 $3|" "$1"
    else
        warn "$2 not found in $1 - set it by hand to $3"
    fi
}

populate_run_dir() {
    # populate <dest> with executable links, physics tables and the
    # namelist/streams templates (Quick Start Guide, steps 1-3)
    local dest="$1"
    [ -n "$MPAS_SRC" ] || MPAS_SRC="$SRC_DIR/MPAS-Model-${MPAS_VERSION}"
    [ -d "$MPAS_SRC" ] || die "MPAS source not found at $MPAS_SRC - run the install phase first"
    mkdir -p "$dest"

    local exe
    for exe in atmosphere_model init_atmosphere_model build_tables; do
        [ -x "$MPAS_SRC/$exe" ] && ln -sf "$MPAS_SRC/$exe" "$dest/$exe"
    done

    local tables="$MPAS_SRC/src/core_atmosphere/physics/physics_wrf/files"
    if [ -d "$tables" ]; then
        cp -f "$tables"/* "$dest"/ 2>/dev/null || true
    else
        warn "physics table directory not found: $tables"
    fi

    local f
    for f in "$MPAS_SRC"/namelist.* "$MPAS_SRC"/streams.* "$MPAS_SRC"/stream_list.*; do
        [ -f "$f" ] && cp -f "$f" "$dest"/
    done
}

do_mkdomain() {
    CURRENT_STAGE="domain"
    mpas_source_tree > /dev/null
    DOMAIN_DIR="$PREFIX/run/$DOMAIN_NAME"
    if [ -e "$DOMAIN_DIR" ]; then
        die "case directory already exists: $DOMAIN_DIR - pick another --mkdomain name (or delete it first)"
    fi
    MPAS_SRC=""
    log "[domain] creating case: $DOMAIN_DIR"
    populate_run_dir "$DOMAIN_DIR"

    local static_name="" mesh_dir="$PREFIX/static"
    mkdir -p "$mesh_dir"

    # 1) a --static file wins
    if [ -n "$STATIC_FILE" ]; then
        cp -f "$STATIC_FILE" "$DOMAIN_DIR/"
        static_name=$(basename "$STATIC_FILE")
        log "[domain] static file copied from --static: $static_name"
    fi

    # 2) mesh + static from the NCAR mesh library (x1.<N> tarballs)
    if [ -z "$static_name" ] && [ -n "$MESH_NAME" ]; then
        local mesh_tb="$mesh_dir/${MESH_NAME}.tar.gz"
        local static_tb="$mesh_dir/${MESH_NAME}_static.tar.gz"
        if [ ! -f "$mesh_dir/${MESH_NAME}.static.nc" ]; then
            log "[domain] fetching mesh $MESH_NAME from the NCAR mesh library"
            fetch_any "$mesh_tb" "${MPAS_MESH_URL_BASE}/${MESH_NAME}.tar.gz"
            fetch_any "$static_tb" "${MPAS_MESH_URL_BASE}/${MESH_NAME}_static.tar.gz"
            unpack "$mesh_tb" "$mesh_dir"
            unpack "$static_tb" "$mesh_dir"
        else
            log "[domain] mesh $MESH_NAME cached in $mesh_dir"
        fi
        # link graph.info, a matching partition file (if shipped) and the static
        if [ -f "$mesh_dir/${MESH_NAME}.graph.info" ]; then
            ln -sf "$mesh_dir/${MESH_NAME}.graph.info" "$DOMAIN_DIR/graph.info"
        else
            warn "graph.info not found for $MESH_NAME in $mesh_dir - mesh decomposition will be unavailable"
        fi
        local sf="$mesh_dir/${MESH_NAME}.static.nc"
        if [ -f "$sf" ]; then
            ln -sf "$sf" "$DOMAIN_DIR/$(basename "$sf")"
            static_name=$(basename "$sf")
        else
            sf=$(find "$mesh_dir" -maxdepth 2 -name "*${MESH_NAME}*static*" 2>/dev/null | head -1)
            if [ -n "$sf" ]; then
                ln -sf "$sf" "$DOMAIN_DIR/$(basename "$sf")"
                static_name=$(basename "$sf")
            fi
        fi
    fi

    # 3) fall back to any cached static file
    if [ -z "$static_name" ] && [ -z "$MESH_NAME" ]; then
        local cand
        cand=$(find "$mesh_dir" -maxdepth 2 \( -name "*.static.nc" -o -name "static*.nc" \) 2>/dev/null | head -1)
        if [ -n "$cand" ]; then
            ln -sf "$cand" "$DOMAIN_DIR/$(basename "$cand")"
            static_name=$(basename "$cand")
            log "[domain] using cached static file: $cand"
        fi
    fi

    # patch config_mesh_name in the namelists
    if [ -n "$MESH_NAME" ]; then
        local nl
        for nl in "$DOMAIN_DIR/namelist.atmosphere" "$DOMAIN_DIR/namelist.init_atmosphere"; do
            [ -f "$nl" ] || continue
            if grep -q 'config_mesh_name' "$nl"; then
                sed -i "s|config_mesh_name *=.*|config_mesh_name = '${MESH_NAME}',|" "$nl"
            fi
        done
        log "[domain] config_mesh_name set to '$MESH_NAME'"
    fi

    # the templates hard-code mesh x1.40962 and a generic partition prefix
    if [ -n "$MESH_NAME" ]; then
        sed -i "s/x1\.40962/${MESH_NAME}/g" "$DOMAIN_DIR"/streams.init_atmosphere "$DOMAIN_DIR"/streams.atmosphere
    fi
    set_nml "$DOMAIN_DIR/namelist.init_atmosphere" config_block_decomp_file_prefix "'graph.info.part.'"
    set_nml "$DOMAIN_DIR/namelist.atmosphere" config_block_decomp_file_prefix "'graph.info.part.'"
    # a ready static file means no WPS_GEOG interpolation is needed
    if [ -n "$static_name" ]; then
        set_nml "$DOMAIN_DIR/namelist.init_atmosphere" config_static_interp false
        set_nml "$DOMAIN_DIR/namelist.init_atmosphere" config_native_gwd_static false
    fi

    # link the static under the filename streams.init_atmosphere expects
    if [ -n "$static_name" ]; then
        local want
        want=$(sed -n 's/.*filename_template="\([^"]*\)".*/\1/p' "$DOMAIN_DIR/streams.init_atmosphere" 2>/dev/null | head -1)
        if [ -n "$want" ] && [ "$want" != "$static_name" ]; then
            ln -sf "$static_name" "$DOMAIN_DIR/$want"
            log "[domain] static file linked as '$want' (per streams.init_atmosphere)"
        else
            log "[domain] static file present as '$static_name' - check the input stream in streams.init_atmosphere"
        fi
    else
        warn "no static file yet - re-run with --mesh x1.<N> or --static FILE, or place one in $PREFIX/static/"
    fi

    # record WPS_GEOG location for custom static generation
    if [ -n "$GEOG_DIR" ]; then
        {
            echo "WPS_GEOG static data: $GEOG_DIR"
            echo "(used when generating custom static fields with WPS geogrid)"
        } > "$DOMAIN_DIR/GEOG_PATH.txt"
        log "[domain] WPS_GEOG data recorded: $GEOG_DIR"
    fi

    log "[domain] case '$DOMAIN_NAME' ready: $DOMAIN_DIR"
    log "[domain] next: $0 --getdata gfs --date YYYYMMDD --cycle 00 --end 24 --step 6 --domain $DOMAIN_NAME"
    log "[domain] then: $0 --run $DOMAIN_NAME --tasks <N>"
}

do_getdata() {
    CURRENT_STAGE="data"
    local GFS_DIR="$PREFIX/data/gfs/gfs.${GFS_DATE}/${GFS_CYCLE}"
    mkdir -p "$GFS_DIR"
    log "[data] GFS 0.25 deg pgrb2: $GFS_DATE ${GFS_CYCLE}Z, f000-f$GFS_END step $GFS_STEP"
    log "[data] cache directory   : $GFS_DIR"

    # 1) download the forecast files (f000, f<step>, ..., f<end>)
    local f=0 pad url out n_files=0
    while [ "$f" -le "$GFS_END" ]; do
        pad=$(printf '%03d' "$f")
        url="$GFS_URL_BASE/gfs.${GFS_DATE}/${GFS_CYCLE}/atmos/gfs.t${GFS_CYCLE}z.pgrb2.0p25.f${pad}"
        out="$GFS_DIR/gfs.t${GFS_CYCLE}z.pgrb2.0p25.f${pad}"
        fetch_one "$url" "$out" \
            || die "could not download $url - NOMADS limits concurrent users; retry shortly, or reduce --end/--step"
        n_files=$((n_files+1))
        f=$((f + GFS_STEP))
    done
    log "[data] $n_files GFS file(s) available in $GFS_DIR"

    # 2) optional case context: GRIBFILE links + namelist.wps + ungrib
    local ddir=""
    if [ -n "$DOMAIN_NAME" ]; then
        ddir="$PREFIX/run/$DOMAIN_NAME"
        [ -d "$ddir" ] || die "case directory not found: $ddir - create it first with --mkdomain $DOMAIN_NAME"
    else
        case "$PWD" in
            "$PREFIX/run"/*) ddir="$PWD" ;;
        esac
    fi
    if [ -z "$ddir" ]; then
        log "[data] no case directory given (--domain NAME) - GRIB files cached only"
        return 0
    fi

    log "[data] linking GRIBFILE.AAA... into $ddir"
    rm -f "$ddir"/GRIBFILE.*   # stale links from an earlier, longer download
    local i=1 gname
    f=0
    while [ "$f" -le "$GFS_END" ]; do
        pad=$(printf '%03d' "$f")
        gname=$(gribfile_name "$i")
        ln -sf "$GFS_DIR/gfs.t${GFS_CYCLE}z.pgrb2.0p25.f${pad}" "$ddir/$gname"
        i=$((i+1))
        f=$((f + GFS_STEP))
    done

    local start end
    start=$(date -u -d "${GFS_DATE:0:4}-${GFS_DATE:4:2}-${GFS_DATE:6:2} ${GFS_CYCLE}:00:00" '+%Y-%m-%d_%H:%M:%S')
    end=$(date -u -d "${GFS_DATE:0:4}-${GFS_DATE:4:2}-${GFS_DATE:6:2} ${GFS_CYCLE}:00:00 $GFS_END hours" '+%Y-%m-%d_%H:%M:%S')
    cat > "$ddir/namelist.wps" <<EOF
&share
 wrf_core = 'ARW',
 max_dom = 1,
 start_date = '$start',
 end_date   = '$end',
 interval_seconds = $((GFS_STEP * 3600)),
/

&ungrib
 out_format = 'WPS',
 prefix = 'FILE',
/
EOF
    log "[data] wrote $ddir/namelist.wps (start $start, end $end, interval $((GFS_STEP * 3600)) s)"

    # match the case namelists to this GFS cycle
    local nli="$ddir/namelist.init_atmosphere" nla="$ddir/namelist.atmosphere" dur
    dur=$(printf '%d_%02d:00:00' $((GFS_END / 24)) $((GFS_END % 24)))
    set_nml "$nli" config_init_case 7
    set_nml "$nli" config_start_time "'$start'"
    set_nml "$nli" config_stop_time "'$start'"
    set_nml "$nli" config_met_prefix "'FILE'"
    set_nml "$nli" config_fg_interval $((GFS_STEP * 3600))
    set_nml "$nli" config_nfglevels 50
    set_nml "$nla" config_start_time "'$start'"
    set_nml "$nla" config_run_duration "'$dur'"

    if [ -x "$PREFIX/bin/ungrib.exe" ]; then
        ln -sf "$PREFIX/share/wps/Vtable.GFS" "$ddir/Vtable"
        log "[data] running ungrib.exe (log: $ddir/ungrib.log)"
        if ( cd "$ddir" && PATH="$PREFIX/wps/bin:$PATH" LD_LIBRARY_PATH="$PREFIX/wps/grib2/lib:${LD_LIBRARY_PATH:-}" ungrib.exe ) > "$ddir/ungrib.log" 2>&1; then
            log "[data] ungrib complete - FILE:YYYY-MM-DD_HH intermediates ready in $ddir"
        else
            warn "[data] ungrib.exe failed - see $ddir/ungrib.log"
        fi
    else
        log "[data] ungrib.exe not installed - GRIBFILE.* links and namelist.wps are ready; rebuild without --no-wps to run ungrib automatically"
    fi
    log "[data] next: $0 --run ${DOMAIN_NAME:-<case>} --tasks <N>"
}

do_run() {
    CURRENT_STAGE="run"
    mpas_source_tree > /dev/null
    DOMAIN_DIR=$(resolve_domain_dir)
    local ddir="$DOMAIN_DIR"
    cd "$ddir" || die "cannot enter $ddir"

    # executables (linked by --mkdomain)
    local exe missing=""
    for exe in init_atmosphere_model atmosphere_model; do
        [ -x "$ddir/$exe" ] || missing="$missing $exe"
    done
    [ -z "$missing" ] || die "missing executable(s):$missing in $ddir - recreate the case with --mkdomain"

    # MPI task count (default: min(cores, 8))
    if [ "$TASKS" -le 0 ]; then
        TASKS=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
        if [ "$TASKS" -gt 8 ]; then TASKS=8; fi
    fi

    # mesh decomposition for >1 task (Guide Sec. 4.1)
    if [ "$TASKS" -gt 1 ]; then
        local part="graph.info.part.$TASKS" shipped
        shipped="$(readlink -f "$ddir/graph.info" 2>/dev/null || true).part.$TASKS"
        [ -f "$part" ] || [ ! -f "$shipped" ] || cp -f "$shipped" "$ddir/$part"
        if [ ! -f "$part" ]; then
            # the mesh name: --mesh flag, or the case's config_mesh_name
            local mesh="$MESH_NAME"
            if [ -z "$mesh" ] && [ -f "$ddir/namelist.atmosphere" ]; then
                mesh=$(sed -n "s/.*config_mesh_name *= *'\([^']*\)'.*/\1/p" "$ddir/namelist.atmosphere" | head -1)
            fi
            # shipped partition file from the mesh tarball?
            if [ -n "$mesh" ] && [ -f "$PREFIX/static/${mesh}.graph.info.part.$TASKS" ]; then
                cp -f "$PREFIX/static/${mesh}.graph.info.part.$TASKS" "$ddir/graph.info.part.$TASKS"
                log "[run] using shipped partition: ${mesh}.graph.info.part.$TASKS"
            elif [ -f "$ddir/graph.info" ] && [ -x "$PREFIX/bin/gpmetis" ]; then
                log "[run] gpmetis decomposition for $TASKS tasks"
                "$PREFIX/bin/gpmetis" -minconn -contig -niter=200 "$ddir/graph.info" "$TASKS" \
                    || die "gpmetis decomposition failed"
            fi
        fi
        if [ ! -f "$part" ]; then
            warn "no graph.info.part.$TASKS available - falling back to 1 task"
            TASKS=1
        fi
    fi

    # static file must exist before init_atmosphere runs
    local want
    want=$(sed -n 's/.*filename_template="\([^"]*\)".*/\1/p' "$ddir/streams.init_atmosphere" 2>/dev/null | head -1)
    if [ -n "$want" ] && [ ! -e "$ddir/$want" ]; then
        die "static file '$want' (per streams.init_atmosphere) not found in $ddir - create the case with --mesh/--static or link it manually"
    fi

    export PATH="$PREFIX/bin:$PATH"
    export LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}"
    export NETCDF="$PREFIX" PNETCDF="$PREFIX" PIO="$PREFIX"
    export GFORTRAN_CONVERT_UNIT='big_endian:101-200'

    log "[run] case: $ddir  tasks: $TASKS"
    log "[run] init_atmosphere_model (log: $ddir/log.init_atmosphere)"
    if ./init_atmosphere_model > "$ddir/log.init_atmosphere" 2>&1; then
        log "[run] initial conditions created"
    else
        fail_with_log "init_atmosphere_model failed" "$ddir/log.init_atmosphere"
    fi

    log "[run] atmosphere_model under $TASKS task(s) (log: $ddir/log.atmosphere)"
    local rc=0
    if [ "$TASKS" -eq 1 ]; then
        ./atmosphere_model > "$ddir/log.atmosphere" 2>&1 || rc=$?
    else
        mpirun -n "$TASKS" ./atmosphere_model > "$ddir/log.atmosphere" 2>&1 || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        fail_with_log "atmosphere_model failed (exit $rc)" "$ddir/log.atmosphere"
    fi
    log "[run] simulation finished - output files in $ddir"
    log "[run] next: $0 --post ${DOMAIN_NAME:-}"
}

do_post() {
    CURRENT_STAGE="post"
    DOMAIN_DIR=$(resolve_domain_dir)
    local ddir="$DOMAIN_DIR"
    cd "$ddir" || die "cannot enter $ddir"
    log "[post] quick-look in $ddir"

    local newest=""
    newest=$(ls -1t "$ddir"/history.*.nc 2>/dev/null | head -1 || true)
    if [ -z "$newest" ]; then
        die "no history.*.nc files in $ddir - has a run completed?"
    fi
    rm -f "$ddir/latlon.nc"
    log "[post] newest output file: $newest"
    ls -lh "$ddir"/history.*.nc 2>/dev/null | awk '{print "  " $5 "\t" $9}' || true

    if [ -x "$PREFIX/bin/ncdump" ]; then
        log "[post] header of $newest (first 40 lines):"
        "$PREFIX/bin/ncdump" -h "$newest" 2>/dev/null | head -40 || true
    else
        log "[post] ncdump not available - inspect the output with python/netCDF4"
    fi

    if [ -x "$PREFIX/bin/convert_mpas" ]; then
        log "[post] converting to lat/lon with convert_mpas (default grid: global 0.5 deg)"
        if "$PREFIX/bin/convert_mpas" "$newest" > "$ddir/convert.log" 2>&1; then
            log "[post] conversion complete: $ddir/latlon.nc"
            log "[post] customize the grid via a 'target_domain' file; select fields via include_fields/exclude_fields"
        else
            warn "[post] convert_mpas failed - see $ddir/convert.log"
        fi
    else
        log "[post] convert_mpas not installed - rebuild without --no-convert to enable lat/lon conversion"
    fi
}

#--------------------------- 9. MPAS source + build ----------------------------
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
fetch_qhull()      { fetch_any "$TARBALL_DIR/qhull-${QHULL_VERSION}.tar.gz" "${QHULL_URLS[@]}"; }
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

MPAS_SRC=""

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
    begin_logged
    ( set -e
        export PATH="$PREFIX/bin:$PATH"
        export NETCDF="$PREFIX" PNETCDF="$PREFIX" PIO="$PREFIX"
        cd "$MPAS_SRC"
        make -j"$JOBS" gfortran CORE=atmosphere USE_PIO2=true $PRECISION_ARG \
             USER_LDFLAGS="-Wl,-rpath,$PREFIX/lib"
        # AUTOCLEAN=true: rebuild framework objects before the next core
        make -j"$JOBS" gfortran CORE=init_atmosphere USE_PIO2=true AUTOCLEAN=true $PRECISION_ARG
    ) >>"$LOG" 2>&1
    check_logged "MPAS compilation failed" "$LOG"

    # Quick Start check: all three executables must exist
    local exe missing=""
    for exe in atmosphere_model init_atmosphere_model build_tables; do
        [ -x "$MPAS_SRC/$exe" ] || missing="$missing $exe"
    done
    [ -z "$missing" ] || die "MPAS build finished but missing executable(s):$missing (see $LOG)"
    log "[mpas] executables verified: atmosphere_model, init_atmosphere_model, build_tables"
}

#--------------------------- 10. run directory ---------------------------------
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
    # --norefresh (MPAS) flag): keep any user-edited namelists already in place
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
    begin_logged
    ( set -e
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_BUILD_TYPE=Release
        cmake --build build
        cmake --install build
    ) >>"$LOG" 2>&1
    check_logged "ecbuild build failed" "$LOG"
}

build_expat() {
    local LOG="$LOG_DIR/jedi-expat.log"
    local tb="$TARBALL_DIR/expat-${EXPAT_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/expat-${EXPAT_VERSION}"
    log "[expat] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        export CC=gcc
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "expat build failed" "$LOG"
}

build_udunits() {
    local LOG="$LOG_DIR/jedi-udunits.log"
    local tb="$TARBALL_DIR/udunits-${UDUNITS_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/udunits-${UDUNITS_VERSION}"
    log "[udunits] configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        export CC=gcc
        export CPPFLAGS="-I$PREFIX/include"    # expat was installed into $PREFIX
        export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib"
        cd "$srcdir"
        ./configure --prefix="$PREFIX"
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "udunits build failed" "$LOG"
}

build_gsl_lite() {
    local LOG="$LOG_DIR/jedi-gsl-lite.log"
    local tb="$TARBALL_DIR/gsl-lite-${GSL_LITE_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/gsl-lite-${GSL_LITE_VERSION}"
    log "[gsl-lite] header-only cmake install (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5
        cmake --install build
    ) >>"$LOG" 2>&1
    check_logged "gsl-lite build failed" "$LOG"
}

build_eigen() {
    local LOG="$LOG_DIR/jedi-eigen.log"
    local tb="$TARBALL_DIR/eigen-${EIGEN_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/eigen-${EIGEN_VERSION}"
    log "[eigen] header-only cmake install (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        cd "$srcdir"
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DBUILD_TESTING=OFF \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5
        cmake --install build
    ) >>"$LOG" 2>&1
    check_logged "Eigen build failed" "$LOG"
}

build_netcdf_cxx() {
    local LOG="$LOG_DIR/jedi-netcdf-cxx4.log"
    local tb="$TARBALL_DIR/netcdf-cxx4-${NETCDF_CXX_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/netcdf-cxx4-${NETCDF_CXX_VERSION}"
    log "[netcdf-cxx4] cmake against netCDF-C in $PREFIX (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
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
    ) >>"$LOG" 2>&1
    check_logged "netCDF-C++ build failed" "$LOG"
}

build_lapack() {
    local LOG="$LOG_DIR/jedi-lapack.log"
    local tb="$TARBALL_DIR/lapack-${LAPACK_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/lapack-${LAPACK_VERSION}"
    log "[lapack] cmake configure + compile (reference BLAS + LAPACK; log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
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
    ) >>"$LOG" 2>&1
    check_logged "LAPACK build failed" "$LOG"
}

build_boost() {
    local LOG="$LOG_DIR/jedi-boost.log"
    local tb="$TARBALL_DIR/boost_${BOOST_VERSION//./_}.tar.gz"
    local srcdir="$SRC_DIR/boost_${BOOST_VERSION//./_}"
    log "[boost] bootstrap + b2 install (slowest JEDI prerequisite; log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        export CC=gcc CXX=g++
        cd "$srcdir"
        ./bootstrap.sh --prefix="$PREFIX" --without-icu
        ./b2 -j"$JOBS" --without-python --without-mpi install
    ) >>"$LOG" 2>&1
    check_logged "Boost build failed" "$LOG"
}

build_qhull() {
    local LOG="$LOG_DIR/jedi-qhull.log"
    local tb="$TARBALL_DIR/qhull-${QHULL_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/qhull-${QHULL_VERSION}"
    log "[qhull] cmake configure + compile (log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        export CC=gcc CXX=g++
        cd "$srcdir"
        # atlas 0.35+ (TESSELATION) links the imported CMake targets
        # Qhull::qhullcpp (the C++ wrapper, built STATIC-only upstream) and
        # Qhull::qhull_r (the re-entrant C library, SHARED). Both flavors must
        # be built and exported: distro and conda packages build Qhull
        # shared-only, so their QhullConfig.cmake lacks Qhull::qhullcpp and
        # the bundle fails at configure/link time ("Target 'atlas' links to:
        # Qhull::qhullcpp but the target was not found" / "cannot find
        # -lQhull::qhullcpp"). With both flavors ON, QhullConfig.cmake in
        # lib/cmake/Qhull exports Qhull::qhullcpp, Qhull::qhullstatic,
        # Qhull::qhullstatic_r and Qhull::qhull_r.
        cmake -S . -B build \
            -DCMAKE_INSTALL_PREFIX="$PREFIX" \
            -DCMAKE_BUILD_TYPE=Release \
            -DBUILD_SHARED_LIBS=ON \
            -DBUILD_STATIC_LIBS=ON \
            -DCMAKE_POLICY_VERSION_MINIMUM=3.5
        cmake --build build -j"$JOBS"
        cmake --install build
    ) >>"$LOG" 2>&1
    check_logged "Qhull build failed" "$LOG"
    [ -f "$PREFIX/lib/cmake/Qhull/QhullConfig.cmake" ] \
        || die "Qhull installed but $PREFIX/lib/cmake/Qhull/QhullConfig.cmake is missing (see $LOG)"
    if ! grep -q "Qhull::qhullcpp" "$PREFIX/lib/cmake/Qhull/QhullTargets.cmake" 2>/dev/null; then
        warn "the installed Qhull config does not export Qhull::qhullcpp - the bundle configure may fail (see $LOG)"
    fi
    log "[qhull] exported targets Qhull::qhullcpp + Qhull::qhull_r in $PREFIX/lib/cmake/Qhull"
}

patch_esmf_mk_gfortran() {
    # patch_esmf_mk_gfortran <esmf.mk>  -- idempotent, in place
    # ESMF's esmf.mk sets ESMF_F90LINKLIBS = "-lrt -lstdc++ -ldl" for
    # gfortran/mpich builds: the Fortran runtime is added implicitly by the
    # mpif90 driver, so ESMF's own applications link fine. But jedi-cmake's
    # FindESMF builds ESMF_INTERFACE_LINK_LIBRARIES from the ESMF_F90*
    # variables in esmf.mk, and the mpasjedi_*.x executables link the STATIC
    # libesmf.a from the C++ (mpicxx) driver - without -lgfortran that fails:
    #   /usr/bin/ld: libesmf.a(ESMF_Config.o): undefined reference to symbol
    #   '_gfortran_string_scan@@GFORTRAN_8'
    #   /lib/x86_64-linux-gnu/libgfortran.so.5: error adding symbols:
    #   DSO missing from command line
    # Appending -lgfortran to ESMF_F90LINKLIBS puts it into
    # ESMF_INTERFACE_LINK_LIBRARIES, i.e. onto the link line AFTER libesmf.a
    # (the correct order for resolving static-archive symbols).
    local mk="$1"
    [ -f "$mk" ] || return 0
    if sed -e 's/#.*//' "$mk" | grep -q 'ESMF_F90LINKLIBS.*-lgfortran'; then
        return 0    # already carries the Fortran runtime
    fi
    if grep -q '^ *ESMF_F90LINKLIBS' "$mk"; then
        # only uncommented value lines (esmf.mk is machine-generated; a
        # trailing comment's words would leak into the parsed link flags)
        sed -i 's|^\( *ESMF_F90LINKLIBS[[:space:]]*=[[:space:]]*[^#]*\)$|\1 -lgfortran|' "$mk"
    else
        printf 'ESMF_F90LINKLIBS = -lgfortran\n' >> "$mk"
    fi
    if sed -e 's/#.*//' "$mk" | grep -q 'ESMF_F90LINKLIBS.*-lgfortran'; then
        log "[esmf] patched -lgfortran into ESMF_F90LINKLIBS of $mk"
    else
        warn "could not patch -lgfortran into $mk - C++ links of libesmf.a may fail with 'DSO missing from command line'"
    fi
}

build_esmf() {
    local LOG="$LOG_DIR/jedi-esmf.log"
    local tb="$TARBALL_DIR/esmf-${ESMF_VERSION}.tar.gz"
    local srcdir="$SRC_DIR/esmf-${ESMF_VERSION}"
    log "[esmf] make build (30-60 min; log: $LOG)"
    rm -rf "$srcdir"
    unpack "$tb" "$SRC_DIR"
    begin_logged
    ( set -e
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc CXX=mpicxx FC=mpifort
        export ESMF_DIR="$srcdir"
        export ESMF_COMPILER=gfortran
        # ESMF 8.8 aliases ESMF_COMM=mpich3 to mpich with a deprecation
        # warning ("For MPICH3 and up, please use ESMF_COMM=mpich") - use the
        # supported value directly; the build platform dir then is
        # libO/Linux.gfortran.64.mpich.default
        export ESMF_COMM=mpich
        export ESMF_BOPT=O
        export ESMF_ABI=64
        export ESMF_INSTALL_PREFIX="$PREFIX"
        # flat install layout: without explicit dirs, ESMF buries libraries and
        # esmf.mk in lib/libO/<platform> (which breaks the bundle's rpath and
        # the simple esmf.mk expectations)
        export ESMF_INSTALL_BINDIR="$PREFIX/bin"
        export ESMF_INSTALL_LIBDIR="$PREFIX/lib"
        export ESMF_INSTALL_MODDIR="$PREFIX/mod"
        export ESMF_INSTALL_INCLUDEDIR="$PREFIX/include"
        cd "$srcdir"
        make -j"$JOBS"
        make install
    ) >>"$LOG" 2>&1
    check_logged "ESMF build failed" "$LOG"

    # jedi-cmake's FindESMF module needs a reachable esmf.mk file. Search the
    # whole prefix (older installs keep the binO/libO/<platform> subtrees) and
    # the build tree before giving up.
    local mk=""
    mk=$(find "$PREFIX" -path "$PREFIX/src" -prune -o -type f -name esmf.mk -print 2>/dev/null | head -1)
    if [ -z "$mk" ]; then
        mk=$(find "$srcdir" -maxdepth 4 -type f -name esmf.mk 2>/dev/null | head -1)
    fi
    if [ -z "$mk" ]; then
        die "esmf.mk was not generated by the ESMF install - locate it and set ESMFMKFILE, or check $LOG"
    fi
    mkdir -p "$PREFIX/lib"
    if [ "$mk" != "$PREFIX/lib/esmf.mk" ]; then
        cp -f "$mk" "$PREFIX/lib/esmf.mk"
        log "[esmf] canonical copy: $PREFIX/lib/esmf.mk"
    fi
    patch_esmf_mk_gfortran "$PREFIX/lib/esmf.mk"
    export ESMFMKFILE="$PREFIX/lib/esmf.mk"
    log "[esmf] esmf.mk ready: $ESMFMKFILE"
}

build_mpas_jedi() {
    local LOG="$LOG_DIR/mpas-jedi.log"
    local BUNDLE_SRC="$SRC_DIR/mpas-bundle"
    local BUILD="$SRC_DIR/mpas-bundle-build"
    [ -d "$BUNDLE_SRC/.git" ] || die "mpas-bundle source not found at $BUNDLE_SRC - was it downloaded?"
    rm -rf "$BUILD"    # always configure the bundle from scratch

    # system tools the bundle needs: bison/flex (eckit SQL parser). Qhull is
    # deliberately NOT taken from the system or a conda env: atlas 0.35+
    # (TESSELATION, required by saber) links the imported targets
    # Qhull::qhullcpp / Qhull::qhull_r, which shared-only Qhull packages do
    # not export - the 22-qhull stage builds a complete Qhull into $PREFIX.
    command -v bison >/dev/null && command -v flex >/dev/null \
        || die "MPAS-JEDI needs: sudo apt-get install bison flex"
    if [ ! -f "$PREFIX/lib/cmake/Qhull/QhullConfig.cmake" ]; then
        warn "no prefix Qhull (\$PREFIX/lib/cmake/Qhull) - a system/conda Qhull will be discovered instead and may lack the Qhull::qhullcpp target (re-run without --no-metis-style skips, or delete the jedi-qhull stamp to build it)"
    fi
    # JEDI's FindNetCDF looks for libnetcdf_c++4, the CMake build of
    # netCDF-C++ installs libnetcdf-cxx4
    [ -e "$PREFIX/lib/libnetcdf-cxx4.so" ] \
        && ln -sfn libnetcdf-cxx4.so "$PREFIX/lib/libnetcdf_c++4.so"
    # bundle 4.0.1 pins are older than its oops 1.13.0 needs: atlas 0.35.0,
    # and eckit 1.27.0 (first with mpi::comm(std::string_view))
    sed -i -E -e '/PROJECT atlas /s/TAG 0\.34\.0/TAG 0.35.0/' \
              -e '/PROJECT eckit /s/TAG 1\.24\.4/TAG 1.27.0/' "$BUNDLE_SRC/CMakeLists.txt"

    # ESMF: make sure esmf.mk is reachable and PATCHED before the bundle
    # configures. Self-healing for ESMF installs that kept the binO/libO/
    # <platform> layout (esmf.mk at $PREFIX/lib/libO/<platform>/esmf.mk, or
    # only in the build tree under $PREFIX/src): copy one to the canonical
    # $PREFIX/lib/esmf.mk so that every configure wave of the superbuild sees
    # the SAME existing file (otherwise the first wave configures MPAS for
    # the internal ESMF stub while a later wave switches to the external
    # ESMF). The canonical copy then gets -lgfortran patched into
    # ESMF_F90LINKLIBS (see patch_esmf_mk_gfortran) so the C++-driven links
    # of the static libesmf.a resolve the Fortran runtime.
    local esmf_libdir=""
    local QHULL_PIN=""
    if [ "$WITH_ESMF" = true ]; then
        if [ ! -f "$PREFIX/lib/esmf.mk" ]; then
            local esmf_mk
            esmf_mk=$(find "$PREFIX/lib" "$PREFIX/bin" "$PREFIX/mod" "$PREFIX/src" \
                          -type f -name esmf.mk -print 2>/dev/null | head -1)
            if [ -n "$esmf_mk" ]; then
                cp -f "$esmf_mk" "$PREFIX/lib/esmf.mk"
                log "[mpas-jedi] canonical esmf.mk copy created: $PREFIX/lib/esmf.mk (from $esmf_mk)"
            fi
        fi
        if [ ! -f "$PREFIX/lib/esmf.mk" ]; then
            die "--with-esmf: esmf.mk not found under $PREFIX - run the ESMF stage first or set ESMFMKFILE manually"
        fi
        patch_esmf_mk_gfortran "$PREFIX/lib/esmf.mk"
        export ESMFMKFILE="$PREFIX/lib/esmf.mk"
        esmf_libdir="$PREFIX/lib"
        log "[mpas-jedi] ESMFMKFILE=$ESMFMKFILE"
    fi
    # pin Qhull to the prefix build (stage 22-qhull) so a conda env or system
    # Qhull (shared-only, no Qhull::qhullcpp target) cannot be picked instead
    if [ -f "$PREFIX/lib/cmake/Qhull/QhullConfig.cmake" ]; then
        QHULL_PIN="-DQhull_DIR=$PREFIX/lib/cmake/Qhull"
    fi

    # --precision maps to the bundle's MPAS_DOUBLE_PRECISION (default ON)
    local DPFLAG="ON"
    [ "$PRECISION" = "single" ] && DPFLAG="OFF"

    log "[mpas-jedi] configure + compile of mpas-bundle $BUNDLE_VERSION (log: $LOG)"
    log "[mpas-jedi] this clones ~15 JEDI repositories at configure time and can take 2-4 hours"
    begin_logged
    ( set -e
        export PATH="$PREFIX/bin:$PATH"
        export CC=mpicc CXX=mpicxx FC=mpifort
        export CMAKE_PREFIX_PATH="$PREFIX"
        export NetCDF_ROOT="$PREFIX" PnetCDF_ROOT="$PREFIX" PIO_ROOT="$PREFIX"
        export BOOST_ROOT="$PREFIX" LAPACK_ROOT="$PREFIX" UDUNITS2_ROOT="$PREFIX"
        export gsl_lite_DIR="$PREFIX/share/cmake/gsl-lite"
        export GIT_LFS_SKIP_SMUDGE=1   # tests are off: keep LFS data as pointers
        # isolate the link environment from the login environment: an active
        # conda env (miniforge3/anaconda/miniconda) leaves its lib dir in
        # LD_LIBRARY_PATH, where it shadows this prefix's BLAS/LAPACK/libgomp
        # in every binary built here ("cannot generate a safe runtime search
        # path" warnings). Everything needed is in $PREFIX/lib (rpath'd) or a
        # system default path, so start LD_LIBRARY_PATH over.
        export LD_LIBRARY_PATH="$PREFIX/lib"
        if [ "$WITH_ESMF" = true ]; then
            export ESMFMKFILE="${ESMFMKFILE:-$PREFIX/lib/esmf.mk}"
            export ESMF_ROOT="$PREFIX" ESMF_DIR="$PREFIX"
        fi
        mkdir -p "$BUILD"
        cd "$BUILD"
        # Pin Qhull to the prefix build (stage 22-qhull) when it exists:
        # find_package(Qhull) also searches PATH-derived prefixes, so an
        # active conda env's QhullConfig.cmake can be picked up instead - it
        # does not export Qhull::qhullcpp and breaks the atlas configure/link
        # step ($QHULL_PIN is empty when the prefix Qhull is absent, letting a
        # system Qhull that does provide the targets be used).
        # cmake and make are chained with && because errexit is suppressed
        # inside a || - guarded group: without the chain a failed configure
        # would run make against the stale Makefiles and could mask the
        # failure when make happens to succeed on them.
        cmake "$BUNDLE_SRC" \
            -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_INSTALL_PREFIX="$PREFIX/mpas-jedi" \
            -DCMAKE_BUILD_RPATH="$PREFIX/lib${esmf_libdir:+;$esmf_libdir}" \
            -DCMAKE_INSTALL_RPATH="$PREFIX/lib${esmf_libdir:+;$esmf_libdir}" \
            -DBUNDLE_SKIP_ECKIT=OFF \
            -DBUNDLE_SKIP_FCKIT=OFF \
            -DBUNDLE_SKIP_ATLAS=OFF \
            -DENABLE_OMP=ON \
            -DBUILD_IODA_CONVERTERS=OFF \
            -DBUILD_TESTING=OFF \
            -DENABLE_IODA_DATA=OFF \
            -DENABLE_UFO_DATA=OFF \
            -DENABLE_MPAS_JEDI_DATA=OFF \
            -DMPAS_DOUBLE_PRECISION=$DPFLAG \
            ${QHULL_PIN:+"$QHULL_PIN"} &&
        make -j"$JOBS"
    ) >>"$LOG" 2>&1
    check_logged "MPAS-JEDI bundle build failed" "$LOG"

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
# Toolkit binaries (CLI shim: run/mpas -> src/install_mpas.sh):
export WPS_DIR="\$MPAS_PREFIX/wps"                 # ungrib.exe + bundled GRIB2 libs
export CONVERT_MPAS_BIN="\$MPAS_PREFIX/bin/convert_mpas"
# Mesh decomposition helper (Guide Sec. 4.1):
#   gpmetis -minconn -contig -niter=200 graph.info <N MPI tasks>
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
# Prefer this prefix's BLAS/LAPACK/Qhull/libgomp at runtime: LD_LIBRARY_PATH
# entries from an active conda env would otherwise shadow them (first match
# wins over the binaries' runpath).
export LD_LIBRARY_PATH="\$MPAS_PREFIX/lib:\$MPAS_JEDI_BUILD/lib:\${LD_LIBRARY_PATH:-}"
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
        # the real ESMF library dir (libO/<platform> layout) from the mk file
        local esmf_libdir esmf_libsdir
        esmf_libdir=$(dirname "${ESMFMKFILE:-$PREFIX/lib/esmf.mk}")
        esmf_libsdir=""
        [ -f "$PREFIX/lib/esmf.mk" ] \
            && esmf_libsdir=$(sed -n 's/^ *ESMF_LIBSDIR[[:space:]]*=[[:space:]]*//p' "$PREFIX/lib/esmf.mk" | head -1)
        [ -n "$esmf_libsdir" ] && esmf_libdir="$esmf_libsdir"
        cat >> "$envf" <<EOF
export ESMFMKFILE="${ESMFMKFILE:-$PREFIX/lib/esmf.mk}"
export ESMF_ROOT="$PREFIX"
export ESMF_DIR="$PREFIX"
export ESMF_LIBDIR="$esmf_libdir"
export LD_LIBRARY_PATH="\$ESMF_LIBDIR:\$LD_LIBRARY_PATH"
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
    echo
    echo "  Next steps:"
    echo "    1. source $PREFIX/mpas-env.sh"
    echo "    2. cd $PREFIX/run"
    echo "    3. edit namelist.atmosphere / streams.atmosphere for your experiment"
    echo "    4. ./init_atmosphere_model          # create initial conditions"
    echo "    5. mpirun -n <tasks> ./atmosphere_model"
    echo
    echo "  Mesh partitioning for <N> MPI tasks (Guide Sec. 4.1):"
    echo "    gpmetis -minconn -contig -niter=200 graph.info <N>"
    echo "    -> copy the resulting graph.info.part.<N> into the run directory"
    echo
    echo "  Toolkit phases (CLI shim: $PREFIX/run/mpas):"
    echo "    cd $PREFIX/run"
    echo "    ./mpas --mkdomain <case> --mesh x1.40962   # create a case"
    echo "    ./mpas --getdata gfs --date YYYYMMDD --cycle 00 --end 24 --step 6"
    echo "    ./mpas --run <case> --tasks 4"
    echo "    ./mpas --post <case>"
    echo "    (meshes/static cached in $PREFIX/static; GFS in $PREFIX/data/gfs)"
    echo
    echo "  Release management (rerun this script with):"
    echo "    --update            move to the newest available MPAS release"
    echo "                        (libraries are kept; the old source tree goes"
    echo "                         to MPAS-Model-<ver>.old, or is deleted with --scour)"
    echo "    --list / --listall  show the available releases"
    echo "    --install <ver>     install a specific release"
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

#--------------------------- main ----------------------------------------------
main() {
    log "==============================================================================="
    log " install_mpas.sh v$SCRIPT_VERSION - MPAS-Atmosphere end-to-end toolkit"
    log " phases: install -> domain -> data (GFS) -> run -> post-processing"
    log " build order per MPAS-Atmosphere User's Guide v8.4.2, Ch. 2-4"
    if [ "$DOMAIN_MODE" = true ]; then
        log "mode              : create domain '$DOMAIN_NAME' (mesh: ${MESH_NAME:-none})"
    elif [ "$GETDATA_MODE" = true ]; then
        log "mode              : download $GETDATA_SOURCE data (f000-f$GFS_END, step $GFS_STEP)"
    elif [ "$RUN_MODE" = true ]; then
        log "mode              : run case (${DOMAIN_NAME:-auto-detect})"
    elif [ "$POST_MODE" = true ]; then
        log "mode              : post-processing (${DOMAIN_NAME:-auto-detect})"
    elif [ "$UPDATE_MODE" = true ]; then
        log "mode              : update (target release: v$MPAS_VERSION)"
    elif [ "$INSTALL_MODE" = true ]; then
        log "mode              : install release v$MPAS_VERSION"
    fi
    log "==============================================================================="

    stage_preflight

    # refresh the toolkit copy from the running script BEFORE any build stage
    # runs: build_mpas_jedi wipes $SRC_DIR/mpas-bundle-build with rm -rf, and
    # a script run from inside that directory has its own file deleted
    # mid-run (bash keeps executing from its open fd) - without the early
    # snapshot the CLI-shim refresh at the end would silently fail and
    # $PREFIX/run/mpas would keep pointing at the older toolkit version
    snapshot_toolkit_copy || true

    # toolkit phases need the install prefix but skip release checks and builds
    if [ "$DOMAIN_MODE" = true ] || [ "$GETDATA_MODE" = true ] || [ "$RUN_MODE" = true ] || [ "$POST_MODE" = true ]; then
        install_cli_shim
        if [ "$DOMAIN_MODE" = true ]; then
            do_mkdomain
        elif [ "$GETDATA_MODE" = true ]; then
            do_getdata
        elif [ "$RUN_MODE" = true ]; then
            do_run
        else
            do_post
        fi
        exit 0
    fi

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
    if [ "$WITH_JEDI" = true ]; then
        fetch_ecbuild
        fetch_expat
        fetch_udunits
        fetch_gsl_lite
        fetch_eigen
        fetch_netcdf_cxx
        fetch_lapack
        fetch_boost
        fetch_qhull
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

    # later stages (and resumed runs that skip MPICH) need the prefix tools
    export PATH="$PREFIX/bin:$PATH"
    # CMake >= 4 rejects old projects such as METIS 5.1.0 without this
    export CMAKE_POLICY_VERSION_MINIMUM=3.5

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
        run_stage "9-wps"           "$STAMP_DIR/wps.done"           build_wps
    else
        log "[wps] skipped (--no-wps)"
    fi
    if [ "$WITH_CONVERT" = true ]; then
        run_stage "10-convert-mpas" "$STAMP_DIR/convert-mpas.done"  build_convert_mpas
    else
        log "[convert-mpas] skipped (--no-convert)"
    fi

    # The MPAS-dependent stamps carry the release (and precision) so that an
    # --update to a new release rebuilds exactly these stages while the already
    # built libraries above stay stamped
    run_stage "11-mpas-source" "$STAMP_DIR/mpas-source-${MPAS_VERSION}.done"             build_mpas_source
    run_stage "12-mpas-cores"  "$STAMP_DIR/mpas-cores-${MPAS_VERSION}-${PRECISION}.done"  build_mpas_cores
    run_stage "13-rundir"      "$STAMP_DIR/rundir-${MPAS_VERSION}.done"                  build_rundir

    if [ "$WITH_JEDI" = true ]; then
        run_stage "14-ecbuild"     "$STAMP_DIR/jedi-ecbuild.done"     build_ecbuild
        run_stage "15-expat"       "$STAMP_DIR/jedi-expat.done"       build_expat
        run_stage "16-udunits"     "$STAMP_DIR/jedi-udunits.done"     build_udunits
        run_stage "17-gsl-lite"    "$STAMP_DIR/jedi-gsl-lite.done"    build_gsl_lite
        run_stage "18-eigen"       "$STAMP_DIR/jedi-eigen.done"       build_eigen
        run_stage "19-netcdf-cxx4" "$STAMP_DIR/jedi-netcdf-cxx4.done" build_netcdf_cxx
        run_stage "20-lapack"      "$STAMP_DIR/jedi-lapack.done"      build_lapack
        run_stage "21-boost"       "$STAMP_DIR/jedi-boost.done"       build_boost
        run_stage "22-qhull"       "$STAMP_DIR/jedi-qhull.done"       build_qhull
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
    install_cli_shim
    print_summary
}

main "$@"