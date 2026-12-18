{
  config,
  lib,
  pkgs,
  ...
}:
# Rootful Distrobox container (Ubuntu 24.04 + systemd) running the official AWS VPN Client.
# Shares the host network, so the VPN applies to the whole host.
# Launch: GNOME search ("AWS VPN Client") or `awsvpn-gui`.
# First run (and after every change to this module): `awsvpn-setup` (recreates the container).
let
  containerName = "awsvpn";
  downloadUrl = version: "https://d20adtppz83p9s.cloudfront.net/GTK/${version}/awsvpnclient_amd64.deb";
  podman = config.virtualisation.podman.package;

  # Unofficial source, but looks equal to the official AWS Client VPN icon.
  awsvpnIcon = pkgs.fetchurl {
    name = "awsvpn-icon.png";
    url = "https://cloud-icons.onemodel.app/aws/Architecture-Service-Icons_01312023/Arch_Networking-Content-Delivery/64/Arch_AWS-Client-VPN_64.png";
    hash = "sha256-84BnURTSHHS7TGTGl3bUuZ7X7HSH7IDjoRlal0EUOwo=";
  };

  # Bind-mounted into the container as xdg-open: hands SAML URLs to the host via the shared $HOME.
  xdgOpenStub = pkgs.writeScript "xdg-open" ''
    #!/bin/sh
    d="$HOME/.cache/awsvpn"
    mkdir -p "$d"
    printf '%s\n' "$1" > "$d/open-url"
  '';

  # Host side: opens the URL in the default browser (http/https only).
  openUrlHandler = pkgs.writeShellScript "awsvpn-open-url" ''
    url="$(${pkgs.coreutils}/bin/head -n1 "$HOME/.cache/awsvpn/open-url")"
    case "$url" in
      https://*|http://*) exec ${pkgs.xdg-utils}/bin/xdg-open "$url" ;;
      *) echo "awsvpn: refusing to open non-http(s) URL" >&2; exit 1 ;;
    esac
  '';
in {
  options = {
    version = lib.mkOption {
      type = lib.types.str;
      default = "latest";
      description = "Client version path on the AWS download host ('latest' is not pinned).";
    };
  };

  config = cfg: let
    # Runs as root via a single pkexec prompt; enters the container as the calling user.
    guiLauncherRoot = pkgs.writeShellApplication {
      name = "awsvpn-gui-root";
      runtimeInputs = [pkgs.distrobox podman pkgs.coreutils pkgs.glibc.bin];
      text = ''
        uid="''${PKEXEC_UID:?must be started via pkexec}"
        user="$(id -nu "$uid")"
        home="$(getent passwd "$uid" | cut -d: -f6)"

        export USER="$user" HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid"
        unset DBX_SUDO_PROGRAM

        exec distrobox enter --root ${containerName} -- \
          env -u LD_LIBRARY_PATH -u LD_PRELOAD -u LD_AUDIT "/opt/awsvpnclient/AWS VPN Client"
      '';
    };

    guiLauncher = pkgs.writeShellApplication {
      name = "awsvpn-gui";
      text = ''
        # pkexec drops the environment, so forward the display variables.
        args=()
        for v in DISPLAY WAYLAND_DISPLAY XAUTHORITY XDG_CURRENT_DESKTOP DBUS_SESSION_BUS_ADDRESS; do
          if [ -n "''${!v:-}" ]; then args+=("$v=''${!v}"); fi
        done

        exec /run/wrappers/bin/pkexec ${pkgs.coreutils}/bin/env "''${args[@]}" \
          ${guiLauncherRoot}/bin/awsvpn-gui-root
      '';
    };

    desktopItem = pkgs.makeDesktopItem {
      name = "awsvpn";
      desktopName = "AWS VPN Client";
      comment = "Connect to AWS Client VPN (runs in a Distrobox container)";
      exec = "${guiLauncher}/bin/awsvpn-gui";
      icon = "${awsvpnIcon}";
      terminal = false;
      categories = ["Network"];
      keywords = ["aws" "vpn" "client" "network"];
    };
  in {
    virtualisation.podman.enable = true;

    boot.kernelModules = ["tun"];
    networking.firewall.checkReversePath = lib.mkDefault "loose";

    environment.etc."distrobox/${containerName}.ini".source = pkgs.writeText "awsvpn-distrobox.ini" ''
      [${containerName}]
      image=docker.io/library/ubuntu:24.04
      root=true
      init=true
      start_now=true
      additional_packages="systemd libpam-systemd ca-certificates curl iproute2 iptables libasound2t64"
      volume="${xdgOpenStub}:/usr/local/bin/xdg-open:ro"
    '';

    environment.systemPackages = [
      pkgs.distrobox
      guiLauncher
      desktopItem

      # Run as your own user (not root) so the container user matches you.
      (pkgs.writeShellApplication {
        name = "awsvpn-setup";
        runtimeInputs = [pkgs.distrobox podman];
        text = ''
          distrobox-assemble create --replace --file /etc/distrobox/${containerName}.ini

          # Install after boot: the package's postinst calls systemctl, which needs systemd as PID 1.
          distrobox enter --root ${containerName} -- sudo sh -c '
            systemctl is-system-running --wait >/dev/null 2>&1 || true
            dpkg -s awsvpnclient >/dev/null 2>&1 && exit 0
            curl -fsSL ${downloadUrl cfg.version} -o /tmp/awsvpnclient.deb
            apt-get update
            apt-get install -y /tmp/awsvpnclient.deb
            ldconfig
          '

          # Apply global preferences (runs as root in the container; needs admin privileges).
          distrobox enter --root ${containerName} -- sudo sh -c '
            set -e
            aws-vpn-client put-preference --key enable-telemetry --value false
          '
        '';
      })
    ];

    # Host side of the xdg-open bridge: fires when the container writes a URL to ~/.cache/awsvpn/open-url.
    systemd.user.tmpfiles.rules = [
      "d %h/.cache/awsvpn 0700 - - -"
      "f %h/.cache/awsvpn/open-url 0600 - - -"
    ];

    systemd.user.paths.awsvpn-open-url = {
      wantedBy = ["default.target"];
      pathConfig.PathChanged = "%h/.cache/awsvpn/open-url";
    };

    systemd.user.services.awsvpn-open-url = {
      description = "Open AWS VPN Client SAML URL in the host browser";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${openUrlHandler}";
      };
    };

    # Start the (already created) container at boot so the VPN daemon is available.
    systemd.services.awsvpn-distrobox = {
      description = "Start AWS VPN Distrobox container";
      wantedBy = ["multi-user.target"];
      after = ["network-online.target"];
      wants = ["network-online.target"];
      path = [podman];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "-${podman}/bin/podman start ${containerName}";
        ExecStop = "-${podman}/bin/podman stop ${containerName}";
      };
    };
  };
}
