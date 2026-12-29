{
  pkgs,
  inputs,
  lib,
  ...
}: {
  options.enableNvidiaSupport = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = "Enable bambu-studio's workaround for OpenGL issues on Nvidia GPUs.";
  };

  config = cfg: let
    # Built once (unfree, so not on cache.nixos.org) and shared by all hosts via cachix.
    bambu-studio = pkgs.unstable.bambu-studio.overrideAttrs (old: {
      enableParallelBuilding = false;
    });

    # Same env vars as nixpkgs' `withNvidiaGLWorkaround`, but applied as an outer wrapper
    # so the Nvidia variant doesn't trigger a separate full rebuild.
    bambu-studio-nvidia = pkgs.symlinkJoin {
      name = "bambu-studio-nvidia-${bambu-studio.version}";
      paths = [bambu-studio];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        wrapProgram $out/bin/bambu-studio \
          --set __GLX_VENDOR_LIBRARY_NAME mesa \
          --set __EGL_VENDOR_LIBRARY_FILENAMES /run/opengl-driver/share/glvnd/egl_vendor.d/50_mesa.json \
          --set MESA_LOADER_DRIVER_OVERRIDE zink \
          --set GALLIUM_DRIVER zink
      '';
    };
  in {
    environment.systemPackages = with pkgs; [
      # 3D modeling
      openscad

      # 3D slicing
      (
        if cfg.enableNvidiaSupport
        then bambu-studio-nvidia
        else bambu-studio
      )
    ];
  };
}
