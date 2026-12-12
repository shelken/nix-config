{ config, myvars, ... }:
{
  sops.secrets = {
    "oci-arm-claim/user-ocid" = { };
    "oci-arm-claim/tenancy-ocid" = { };
    "oci-arm-claim/fingerprint" = { };
    "oci-arm-claim/region" = { };
    "oci-arm-claim/private-key-b64" = { };
    "kopia/webhook-url" = { };
  };

  sops.templates."oci-arm-claim.env" = {
    content = ''
      OCI_USER_OCID=${config.sops.placeholder."oci-arm-claim/user-ocid"}
      OCI_TENANCY_OCID=${config.sops.placeholder."oci-arm-claim/tenancy-ocid"}
      OCI_FINGERPRINT=${config.sops.placeholder."oci-arm-claim/fingerprint"}
      OCI_REGION=${config.sops.placeholder."oci-arm-claim/region"}
      OCI_PRIVATE_KEY_B64=${config.sops.placeholder."oci-arm-claim/private-key-b64"}
      WECOM_WEBHOOK_URL=${config.sops.placeholder."kopia/webhook-url"}
    '';
    restartUnits = [ "docker-oci-arm-claim.service" ];
  };

  virtualisation.oci-containers.containers.oci-arm-claim = {
    image = "ghcr.io/oracle/oci-cli:20261209@sha256:4e34755e9e7515190a359b1e2ed227748d762428588aa4a52dbb7dc816f4c0e6";
    autoStart = true;
    entrypoint = "/bin/sh";
    cmd = [
      "-c"
      ''exec "$(head -n1 "$(command -v oci)" | sed 's/^#!//')" -u /app/claim.py''
    ];
    environment = {
      TZ = "Asia/Shanghai";
      PYTHONUNBUFFERED = "1";
      OCI_SHAPE = "VM.Standard.A1.Flex";
      OCI_TARGET_OCPUS = "2";
      OCI_TARGET_MEMORY_GB = "12";
      OCI_BOOT_VOLUME_GB = "50";
      OCI_DISPLAY_NAME = "vps-oc-arm";
      OCI_IMAGE_OS = "Canonical Ubuntu";
      OCI_IMAGE_OS_VERSION = "24.04";
      OCI_SSH_AUTHORIZED_KEYS_JSON = builtins.toJSON myvars.mainSshAuthorizedKeys;
      OCI_INTERVAL_MIN_SECONDS = "90";
      OCI_INTERVAL_MAX_SECONDS = "150";
    };
    environmentFiles = [ config.sops.templates."oci-arm-claim.env".path ];
    networks = [ "homelab" ];
    volumes = [ "${./claim.py}:/app/claim.py:ro" ];
  };
}
