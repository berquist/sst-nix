# Development shells for the SST checkouts in this directory.
#
#   default  Every free dependency: build sst-core, sst-elements (with all
#            free optional libraries), sst-macro, sst-hgcc, juno and the
#            external element from source, run their test suites, and run
#            sst-sqe/dev/run-bamboo-like-github.sh.
#   full     default plus the unfree ones: Intel Pin, CUDA and GPGPU-Sim.
#
# flake.nix also calls this file with the Clang package set (clang.nix) for
# its clang shell.
{
  lib,
  pkgs,
  stdenv,
  mkShell,
  # Compiler of the local builds.  scripts/build.sh reads it from
  # SST_TOOLCHAIN and puts the builds other than GCC in build-<toolchain>/
  # and install-<toolchain>/.
  toolchain ? "gcc",
  # OMPI_CC and OMPI_CXX, so that mpicc and mpicxx use the compiler of
  # stdenv (see clang.nix).
  mpiCompilerEnv ? { },
  python3,
  llvmPackages_20,
  llvmPackages_22,
  mpi,
  lmod,
  sst-core,
  sst-elements-full-free,
  sst-elements-full,
  sst-macro,
  sst-macro-standalone,
  sst-hgcc,
  sst-dumpi,
  sqe-modulefiles,
  sqe-modulefiles-full,
  vanadis-cross-compilers,
  balar-riscv-toolchain,
  balar-gpu-apps-cuda,
  gpu-app-collection-data,
  pebil,
}:

let
  llvm = llvmPackages_22;
  havePebil = lib.meta.availableOn pkgs.stdenv.hostPlatform pebil;

  # sst-core/scripts/clang-format-test.sh requires clang-format 20.  Only
  # its programs, so that the other LLVM programs stay those of llvm.
  clang-format =
    let
      clang = llvmPackages_20.clang-unwrapped;
    in
    pkgs.runCommand "clang-format-${clang.version}" { } ''
      mkdir --parents $out/bin
      ln --symbolic ${clang}/bin/clang-format ${clang}/bin/git-clang-format $out/bin/
    '';

  # The Python packages of all projects, in the interpreter that sst-core
  # embeds (see the README table).
  python = python3.withPackages (
    ps:
    with ps;
    [
      # sst-core test framework
      blessings
      pygments
      testtools
      # sst-macro
      pyyaml
      # sst-hgcc
      lit
      # lint and type checks of sst-core (pyproject.toml)
      mypy
      ruff
    ]
    ++ sst-elements-full-free.pythonDeps ps
  );

  shell =
    {
      elements,
      modulefiles,
      extraEnv ? { },
      extraShellHook ? "",
    }:
    (mkShell.override { inherit stdenv; }) {
      inputsFrom = [
        sst-core
        elements
        sst-macro
        sst-macro-standalone
        sst-hgcc
        sst-dumpi
      ];

      packages = [
        python
        mpi
        lmod
        vanadis-cross-compilers
        # Before clang-tools, which has clang-format 22.
        clang-format
        # sst-core/scripts/clang-tidy.sh.  Before the other LLVM packages, so
        # that the wrapped clang-tidy comes first in PATH: the unwrapped one
        # does not find the C and C++ standard headers.
        llvm.clang-tools
        llvm.clang
        llvm.llvm # FileCheck
        llvm.llvm.dev # llvm-config
      ]
      # Ariel EPA frontend tests (ariel/tests/testsuite_*_Ariel.py)
      ++ lib.optional havePebil pebil
      ++ (with pkgs; [
        # Build
        autoconf
        automake
        libtool
        gnumake
        cmake
        ninja
        pkg-config
        ccache
        # compile_commands.json (scripts/build.sh)
        bear
        gdb
        # Used by sst-sqe/buildsys/bamboo.sh
        git
        wget
        openssl
        patch
        which
        bc
        procps
        # Docs
        doxygen
        # Tasks and lint
        just
        shellcheck
        shfmt
        nixfmt
        # Bash language server; it runs shellcheck and shfmt
        bash-language-server
        # Python language server and type checker (sst-core/pyproject.toml)
        basedpyright
        ty
      ]);

      env = {
        # scripts/build.sh configures sst-elements with these; they are the flags
        # of the sst-elements-full(-free) package.
        SST_ELEMENTS_CONFIGURE_FLAGS = lib.concatStringsSep " " elements.sstConfigureFlags;
        # sst-hgcc and bamboo.sh (hgcc scenarios)
        LLVM_ROOT = "${sst-hgcc.llvmRoot}";
        FILECHECK = "${llvm.llvm}/bin/FileCheck";
        # bamboo.sh loads mpi/openmpi-4.1.4 and friends with `module load`.
        MODULEPATH = "${modulefiles}";
        SST_TOOLCHAIN = toolchain;
      }
      // mpiCompilerEnv
      // lib.optionalAttrs havePebil {
        # The Ariel EPA tests run when this directory exists.
        PEBIL_ROOT = "${pebil}";
      }
      // extraEnv;

      # Lmod's init defines and exports the `module` function, so that
      # bamboo.sh, a child bash, has it.  The embedded interpreter of sst does
      # not see the packages of `python`, so PYTHONPATH carries them.
      # The setup hook of the sst-elements package (an input of sst-hgcc) sets
      # SST_CONFIG_FILE_PATH; the local builds register in install/ instead.
      # The test suites of sst-core and sst-elements import the test framework
      # (sst_unittest and others).  The test engine puts
      # install/sst-core/libexec before PYTHONPATH in sys.path, so the test
      # runs use the installed copy.  The editor tools (basedpyright, ty and
      # mypy) do not know that folder, so PYTHONPATH and MYPYPATH give them the
      # sources of the sst-core checkout.  direnv runs this hook in the
      # directory of .envrc.
      # Lmod's bash init also exports FPATH as its ksh_funcs directory alone.
      # direnv passes that to zsh, where it replaces fpath and breaks
      # completion (_main_complete: function definition file not found).
      # Bash does not use FPATH, so the hook unsets it.
      shellHook = ''
        unset SST_CONFIG_FILE_PATH
        source ${lmod.initDir}/bash
        unset FPATH
        sst_testingframework="$PWD/sst-core/src/sst/core/testingframework"
        export PYTHONPATH="$sst_testingframework:${python}/${python.sitePackages}''${PYTHONPATH:+:$PYTHONPATH}"
        export MYPYPATH="$sst_testingframework''${MYPYPATH:+:$MYPYPATH}"
        unset sst_testingframework
      ''
      # Programs that pebil instruments (the Ariel EPA tests make
      # stream.arielinst and others) need its run-time libraries, such as
      # libaddressstream.so.  PEBIL's bashrc sets this too.
      + lib.optionalString havePebil ''
        export LD_LIBRARY_PATH="${pebil}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      ''
      + extraShellHook;
    };
in
{
  default = shell {
    elements = sst-elements-full-free;
    modulefiles = sqe-modulefiles;
  };

  full = shell {
    elements = sst-elements-full;
    modulefiles = sqe-modulefiles-full;
    # What balar's and ariel's tests read.
    # GPGPU-Sim's runtimeEnv is what its setup_environment sets at run time
    # (balar/README.md sources it).
    extraEnv = sst-elements-full.deps.gpgpu-sim.runtimeEnv // {
      CUDA_INSTALL_PATH = "${sst-elements-full.deps.cuda}";
      GPGPUSIM_ROOT = "${sst-elements-full.deps.gpgpu-sim}";
      INTEL_PIN_DIRECTORY = "${sst-elements-full.deps.intel-pin}";
      # balar's Vanadis tests build CUDA programs for riscv64 with these
      # (balar/README.md).  The LLVM of nixpkgs has the RISCV and NVPTX
      # targets.  The unwrapped Clang, because the wrapper adds the flags
      # of the build platform.
      LLVM_INSTALL_PATH = "${llvm.clang-unwrapped}";
      RISCV_TOOLCHAIN_INSTALL_PATH = "${balar-riscv-toolchain}";
    };
    # The balar tests build the CUDA programs of gpu-app-collection in place
    # and download their data, so it is a checkout, not a package.  Its
    # setup_environment sets the variables of the build (balar/README.md),
    # such as GPUAPPS_SST_MODE, CUDA_VERSION, BINDIR and MAKE_ARGS.  When
    # $NVIDIA_COMPUTE_SDK_LOCATION/../4.2 is missing, it downloads and
    # installs the CUDA 4.2 SDK.  Only the x86_64 builds use that SDK (for
    # libcutil), not the riscv64 builds of SST mode, so an empty directory
    # stops the download.
    #
    # The apps build against CUDA 11 (see balar-gpu-apps-cuda in
    # overlay.nix), through the make variable cuda-install of common.mk.
    # setup_environment still uses the nvcc of CUDA 12.9 for BINDIR, because
    # the test finds the apps in bin/<version of nvcc>.
    #
    # The test runs `make data`, and get_data.sh downloads the data unless
    # data_dirs/ exists.  So the hook extracts the data from the store
    # first.  It is a writable copy, because some apps write into their
    # data/ directory.  data_dirs/ appears only after a complete extraction,
    # because get_data.sh does not repair an incomplete one.
    extraShellHook = ''
      if [[ -d "$PWD/third-party/gpu-app-collection" ]]; then
        export GPUAPPS_ROOT="$PWD/third-party/gpu-app-collection"
        export NVIDIA_COMPUTE_SDK_LOCATION="${
          pkgs.runCommand "no-cuda-sdk-4.2" { } "mkdir --parents $out/4.2"
        }/4.2"
        source "$GPUAPPS_ROOT/src/setup_environment" sst
        export MAKE_ARGS="$MAKE_ARGS cuda-install=${balar-gpu-apps-cuda}"
        if [[ ! -d "$GPUAPPS_ROOT/data_dirs" ]]; then
          echo "Extracting the gpu-app-collection data into $GPUAPPS_ROOT/data_dirs"
          gpuapps_tmp=$(mktemp --directory "$GPUAPPS_ROOT/.data_dirs.XXXXXX")
          if tar --extract --gzip --file ${gpu-app-collection-data} --directory "$gpuapps_tmp"; then
            mv "$gpuapps_tmp/data_dirs" "$GPUAPPS_ROOT/data_dirs"
          fi
          rm --recursive --force "$gpuapps_tmp"
          unset gpuapps_tmp
        fi
      fi
    '';
  };
}
