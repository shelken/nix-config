from __future__ import annotations

import base64
import json
import os
import random
import signal
import sys
import time
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timezone

import oci

BACKOFF_SCHEDULE_SECONDS = (300, 900, 1800)
TRANSIENT_RETRY_DELAY_SECONDS = 60
TRANSIENT_RETRY_MAX_ATTEMPTS = 10
ACTIVE_LIFECYCLE_STATES = frozenset(
    {"MOVING", "PROVISIONING", "RUNNING", "STARTING", "STOPPED", "STOPPING"}
)
RATE_LIMIT_CODES = frozenset({"TooManyRequests"})
FATAL_CODES = frozenset(
    {
        "InvalidParameter",
        "LimitExceeded",
        "NotAuthenticated",
        "NotAuthorized",
        "NotAuthorizedOrNotFound",
        "QuotaExceeded",
        "SignUpRequired",
    }
)

_stop_requested = False


def _handle_stop_signal(_signum: int, _frame: object) -> None:
    global _stop_requested
    _stop_requested = True


def log(level: str, message: str) -> None:
    timestamp = datetime.now(timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M:%S%z")
    print(f"{timestamp} [{level}] {message}", flush=True)


def sleep_interruptible(seconds: float) -> None:
    deadline = time.monotonic() + max(0.0, seconds)
    while not _stop_requested:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return
        time.sleep(min(remaining, 1.0))


def idle_forever(reason: str) -> None:
    log("INFO", f"进入待机模式：{reason}")
    while not _stop_requested:
        sleep_interruptible(3600)


def decode_private_key(raw_value: str) -> str:
    stripped = raw_value.strip()
    if not stripped:
        raise ValueError("OCI_PRIVATE_KEY_B64 为空")
    if "BEGIN " in stripped:
        return stripped.replace("\\n", "\n")
    try:
        decoded = base64.b64decode(stripped, validate=True).decode("utf-8")
    except Exception as exc:
        raise ValueError(
            "OCI_PRIVATE_KEY_B64 不是合法的 Base64 编码，请用 `base64 < key.pem | tr -d '\\n'` 生成"
        ) from exc
    if "BEGIN " not in decoded:
        raise ValueError("解码后的 OCI 私钥缺少 PEM 头（BEGIN ... PRIVATE KEY）")
    return decoded


@dataclass(frozen=True)
class Settings:
    user_ocid: str
    tenancy_ocid: str
    compartment_ocid: str
    fingerprint: str
    region: str
    private_key: str
    subnet_ocid: str
    shape: str
    target_ocpus: int
    target_memory_gb: int
    boot_volume_gb: int
    display_name: str
    image_os: str
    image_os_version: str
    ssh_authorized_keys: str
    interval_min_seconds: int
    interval_max_seconds: int
    wecom_webhook_url: str


def require_env(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        raise ValueError(f"缺少必填环境变量：{name}")
    return value


def load_settings() -> Settings:
    tenancy_ocid = require_env("OCI_TENANCY_OCID")
    keys_raw = require_env("OCI_SSH_AUTHORIZED_KEYS_JSON")
    keys_list = json.loads(keys_raw)
    if not isinstance(keys_list, list) or not keys_list:
        raise ValueError("OCI_SSH_AUTHORIZED_KEYS_JSON 必须是非空 JSON 数组")
    interval_min = int(os.environ.get("OCI_INTERVAL_MIN_SECONDS", "90"))
    interval_max = int(os.environ.get("OCI_INTERVAL_MAX_SECONDS", "150"))
    if interval_min <= 0 or interval_max < interval_min:
        raise ValueError("轮询间隔配置非法")
    return Settings(
        user_ocid=require_env("OCI_USER_OCID"),
        tenancy_ocid=tenancy_ocid,
        compartment_ocid=os.environ.get("OCI_COMPARTMENT_OCID", "").strip()
        or tenancy_ocid,
        fingerprint=require_env("OCI_FINGERPRINT"),
        region=require_env("OCI_REGION"),
        private_key=decode_private_key(require_env("OCI_PRIVATE_KEY_B64")),
        subnet_ocid=os.environ.get("OCI_SUBNET_OCID", "").strip(),
        shape=os.environ.get("OCI_SHAPE", "VM.Standard.A1.Flex").strip(),
        target_ocpus=int(os.environ.get("OCI_TARGET_OCPUS", "2")),
        target_memory_gb=int(os.environ.get("OCI_TARGET_MEMORY_GB", "12")),
        boot_volume_gb=int(os.environ.get("OCI_BOOT_VOLUME_GB", "50")),
        display_name=os.environ.get("OCI_DISPLAY_NAME", "vps-oc-arm").strip(),
        image_os=os.environ.get("OCI_IMAGE_OS", "Canonical Ubuntu").strip(),
        image_os_version=os.environ.get("OCI_IMAGE_OS_VERSION", "24.04").strip(),
        ssh_authorized_keys="\n".join(str(item).strip() for item in keys_list),
        interval_min_seconds=interval_min,
        interval_max_seconds=interval_max,
        wecom_webhook_url=os.environ.get("WECOM_WEBHOOK_URL", "").strip(),
    )


def notify_wecom(webhook_url: str, title: str, lines: list[str]) -> None:
    if not webhook_url:
        log("WARN", "未配置 WECOM_WEBHOOK_URL，跳过企业微信推送")
        return
    body_lines = [f"## {title}", *[f"> {line}" for line in lines]]
    payload = json.dumps(
        {"msgtype": "markdown", "markdown": {"content": "\n".join(body_lines)}}
    ).encode("utf-8")
    request = urllib.request.Request(
        webhook_url,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            raw = response.read().decode("utf-8", errors="replace")
            if response.status >= 300:
                log("WARN", f"企业微信推送返回状态 {response.status}: {raw}")
    except OSError as exc:
        log("WARN", f"企业微信推送失败：{exc}")


def classify_service_error(status: int | None, code: str | None, message: str | None) -> str:
    normalized_code = (code or "").strip()
    normalized_msg = (message or "").lower()
    if status == 429 or normalized_code in RATE_LIMIT_CODES or "too many requests" in normalized_msg:
        return "rate_limit"
    if "out of host capacity" in normalized_msg or "out of capacity" in normalized_msg:
        return "capacity"
    if status == 503:
        return "capacity"
    if normalized_code in FATAL_CODES or (status is not None and 400 <= status < 500):
        return "fatal"
    if status is not None and status >= 500:
        return "transient"
    return "fatal"


def compute_backoff_seconds(rate_limit_streak: int) -> int:
    index = max(0, min(rate_limit_streak - 1, len(BACKOFF_SCHEDULE_SECONDS) - 1))
    return BACKOFF_SCHEDULE_SECONDS[index]


def build_oci_config(settings: Settings) -> dict[str, str]:
    config = {
        "user": settings.user_ocid,
        "key_content": settings.private_key,
        "fingerprint": settings.fingerprint,
        "tenancy": settings.tenancy_ocid,
        "region": settings.region,
    }
    oci.config.validate_config(config)
    return config


def find_existing_arm_instance(
    compute_client: oci.core.ComputeClient, compartment_id: str, shape: str
) -> oci.core.models.Instance | None:
    instances = oci.pagination.list_call_get_all_results(
        compute_client.list_instances,
        compartment_id=compartment_id,
    ).data
    for instance in instances:
        if instance.shape == shape and instance.lifecycle_state in ACTIVE_LIFECYCLE_STATES:
            return instance
    return None


def discover_availability_domains(
    identity_client: oci.identity.IdentityClient, compartment_id: str
) -> list[str]:
    domains = identity_client.list_availability_domains(compartment_id=compartment_id).data
    names = [domain.name for domain in domains if domain.name]
    if not names:
        raise RuntimeError("未发现任何 Availability Domain")
    return names


def subnet_has_ipv6(subnet: oci.core.models.Subnet) -> bool:
    return bool(
        getattr(subnet, "ipv6_cidr_blocks", None)
        or getattr(subnet, "ipv6_cidr_block", None)
    )


def discover_public_subnet(
    vnet_client: oci.core.VirtualNetworkClient, compartment_id: str, override_id: str
) -> tuple[str, str, bool]:
    if override_id:
        subnet = vnet_client.get_subnet(override_id).data
        return subnet.id, subnet.display_name or subnet.id, subnet_has_ipv6(subnet)
    subnets = oci.pagination.list_call_get_all_results(
        vnet_client.list_subnets,
        compartment_id=compartment_id,
    ).data
    for subnet in subnets:
        if (
            subnet.lifecycle_state == "AVAILABLE"
            and not subnet.prohibit_public_ip_on_vnic
        ):
            return subnet.id, subnet.display_name or subnet.id, subnet_has_ipv6(subnet)
    raise RuntimeError("未在 compartment 中找到可用的公有 Subnet")


def discover_arm_image(
    compute_client: oci.core.ComputeClient,
    compartment_id: str,
    shape: str,
    os_name: str,
    os_version: str,
) -> tuple[str, str]:
    images = oci.pagination.list_call_get_all_results(
        compute_client.list_images,
        compartment_id=compartment_id,
        operating_system=os_name,
        shape=shape,
        sort_by="TIMECREATED",
        sort_order="DESC",
    ).data
    matching = [
        img
        for img in images
        if (img.operating_system_version or "").startswith(os_version)
    ]
    minimal = [
        img for img in matching if "minimal" in (img.display_name or "").lower()
    ]
    chosen = (minimal or matching or images)[0] if (minimal or matching or images) else None
    if chosen is None:
        raise RuntimeError(f"未找到适配 {shape} 的 {os_name} {os_version} 镜像")
    return chosen.id, chosen.display_name or chosen.id


def query_limit_available(
    limits_client: oci.limits.LimitsClient,
    tenancy_id: str,
    limit_name: str,
    ad: str,
) -> int | None:
    try:
        data = limits_client.get_resource_availability(
            service_name="compute",
            limit_name=limit_name,
            compartment_id=tenancy_id,
            availability_domain=ad,
        ).data
        return int(data.available) if data.available is not None else None
    except oci.exceptions.ServiceError as exc:
        if exc.status != 400:
            log("WARN", f"查询配额 {limit_name} 失败：{exc.code} {exc.message}")
            return None
    try:
        data = limits_client.get_resource_availability(
            service_name="compute",
            limit_name=limit_name,
            compartment_id=tenancy_id,
        ).data
        return int(data.available) if data.available is not None else None
    except oci.exceptions.ServiceError as exc:
        log("WARN", f"查询区域配额 {limit_name} 失败：{exc.code} {exc.message}")
        return None


def resolve_effective_shape(
    limits_client: oci.limits.LimitsClient,
    tenancy_id: str,
    ad: str,
    target_ocpus: int,
    target_memory_gb: int,
) -> tuple[int, int, str]:
    avail_cores = query_limit_available(
        limits_client, tenancy_id, "standard-a1-core-count", ad
    )
    avail_mem = query_limit_available(
        limits_client, tenancy_id, "standard-a1-memory-count", ad
    )
    if avail_cores is None or avail_mem is None:
        return target_ocpus, target_memory_gb, "未查到实时配额，沿用目标规格"
    if avail_cores <= 0 or avail_mem <= 0:
        return 0, 0, f"账号可用 A1 额度不足（核心剩余 {avail_cores}，内存剩余 {avail_mem} GB）"
    eff_ocpus = min(target_ocpus, avail_cores)
    eff_mem = min(target_memory_gb, avail_mem, eff_ocpus * 6)
    summary = f"账号剩余 A1 额度 {avail_cores}C/{avail_mem}G，实际申请 {eff_ocpus}C/{eff_mem}G"
    return eff_ocpus, eff_mem, summary


def launch_arm_instance(
    compute_client: oci.core.ComputeClient,
    settings: Settings,
    ad: str,
    subnet_id: str,
    assign_ipv6: bool,
    image_id: str,
    ocpus: int,
    memory_gb: int,
) -> oci.core.models.Instance:
    details = oci.core.models.LaunchInstanceDetails(
        availability_domain=ad,
        compartment_id=settings.compartment_ocid,
        display_name=settings.display_name,
        shape=settings.shape,
        shape_config=oci.core.models.LaunchInstanceShapeConfigDetails(
            ocpus=float(ocpus),
            memory_in_gbs=float(memory_gb),
        ),
        create_vnic_details=oci.core.models.CreateVnicDetails(
            subnet_id=subnet_id,
            assign_public_ip=True,
            assign_ipv6_ip=assign_ipv6,
        ),
        source_details=oci.core.models.InstanceSourceViaImageDetails(
            source_type="image",
            image_id=image_id,
            boot_volume_size_in_gbs=settings.boot_volume_gb,
        ),
        metadata={"ssh_authorized_keys": settings.ssh_authorized_keys},
    )
    return compute_client.launch_instance(details).data


def fetch_public_ip(
    compute_client: oci.core.ComputeClient,
    vnet_client: oci.core.VirtualNetworkClient,
    compartment_id: str,
    instance_id: str,
) -> str:
    def lookup() -> str | None:
        attachments = compute_client.list_vnic_attachments(
            compartment_id=compartment_id,
            instance_id=instance_id,
        ).data
        for attachment in attachments:
            if attachment.vnic_id:
                vnic = vnet_client.get_vnic(attachment.vnic_id).data
                if vnic.public_ip:
                    return vnic.public_ip
        return None

    for _ in range(6):
        if _stop_requested:
            return "未知（进程退出）"
        public_ip = retry_transient(lookup, "查询公网 IP")
        if public_ip:
            return public_ip
        sleep_interruptible(5)
    return "尚未分配（请在 OCI 控制台查看）"


class StopRequested(Exception):
    pass


class TransientRetryExhausted(Exception):
    pass


def is_transient_network_error(exc: BaseException) -> bool:
    if isinstance(exc, (oci.exceptions.RequestException, oci.exceptions.ConnectTimeout)):
        return True
    if not isinstance(exc, oci.exceptions.ServiceError):
        return False
    return (
        classify_service_error(exc.status, exc.code, exc.message) == "transient"
        or exc.status is not None and exc.status >= 500
    )


def retry_transient(fn, describe: str):
    for attempt in range(1, TRANSIENT_RETRY_MAX_ATTEMPTS + 1):
        if _stop_requested:
            raise StopRequested()
        try:
            return fn()
        except Exception as exc:
            if not is_transient_network_error(exc):
                raise
            log(
                "WARN",
                f"{describe} 遇到临时故障（{attempt}/{TRANSIENT_RETRY_MAX_ATTEMPTS}），"
                f"{TRANSIENT_RETRY_DELAY_SECONDS}s 后重试：{exc}",
            )
            sleep_interruptible(TRANSIENT_RETRY_DELAY_SECONDS)
    raise TransientRetryExhausted(describe)


def run_claim_loop(settings: Settings) -> None:
    oci_cfg = build_oci_config(settings)
    compute_client = oci.core.ComputeClient(oci_cfg)
    identity_client = oci.identity.IdentityClient(oci_cfg)
    vnet_client = oci.core.VirtualNetworkClient(oci_cfg)
    limits_client = oci.limits.LimitsClient(oci_cfg)

    existing = retry_transient(
        lambda: find_existing_arm_instance(
            compute_client, settings.compartment_ocid, settings.shape
        ),
        "检查已有 A1 实例",
    )
    if existing is not None:
        notify_wecom(
            settings.wecom_webhook_url,
            "OCI ARM 已有实例，跳过申请",
            [
                f"**区域**: `{settings.region}`",
                f"**实例**: `{existing.display_name}` (`{existing.lifecycle_state}`)",
                f"**OCID**: `{existing.id}`",
                "已切入待机态，可从 vps-cc 移除 `oci-arm-claim` 服务。",
            ],
        )
        idle_forever(f"已有运行/存在的 A1 实例 {existing.id}")
        return

    ads = retry_transient(
        lambda: discover_availability_domains(identity_client, settings.compartment_ocid),
        "发现 Availability Domain",
    )
    subnet_id, subnet_name, assign_ipv6 = retry_transient(
        lambda: discover_public_subnet(
            vnet_client, settings.compartment_ocid, settings.subnet_ocid
        ),
        "发现公有 Subnet",
    )
    image_id, image_name = retry_transient(
        lambda: discover_arm_image(
            compute_client,
            settings.compartment_ocid,
            settings.shape,
            settings.image_os,
            settings.image_os_version,
        ),
        "发现 ARM 镜像",
    )
    ocpus, memory_gb, quota_note = retry_transient(
        lambda: resolve_effective_shape(
            limits_client,
            settings.tenancy_ocid,
            ads[0],
            settings.target_ocpus,
            settings.target_memory_gb,
        ),
        "查询 A1 配额",
    )
    if ocpus <= 0 or memory_gb <= 0:
        notify_wecom(
            settings.wecom_webhook_url,
            "OCI ARM 申领停止（配额不足）",
            [
                f"**区域**: `{settings.region}`",
                f"**说明**: {quota_note}",
            ],
        )
        idle_forever(quota_note)
        return

    log(
        "INFO",
        f"启动完成：region={settings.region} ads={ads} shape={ocpus}C/{memory_gb}G "
        f"subnet={subnet_name} ipv6={'on' if assign_ipv6 else 'off'} image={image_name} ({quota_note})",
    )
    notify_wecom(
        settings.wecom_webhook_url,
        "OCI ARM 自动申领已启动",
        [
            f"**区域**: `{settings.region}`",
            f"**AD**: `{', '.join(ads)}`",
            f"**规格**: `{ocpus} OCPU / {memory_gb} GB / {settings.boot_volume_gb} GB 磁盘`",
            f"**配额**: {quota_note}",
            f"**镜像**: `{image_name}`",
            f"**子网**: `{subnet_name}`",
            f"**间隔**: `{settings.interval_min_seconds}-{settings.interval_max_seconds}s`",
        ],
    )

    attempt = 0
    rate_limit_streak = 0
    while not _stop_requested:
        existing = retry_transient(
            lambda: find_existing_arm_instance(
                compute_client, settings.compartment_ocid, settings.shape
            ),
            "检查已有 A1 实例",
        )
        if existing is not None:
            notify_wecom(
                settings.wecom_webhook_url,
                "OCI ARM 检测到已有实例，停止申领",
                [
                    f"**区域**: `{settings.region}`",
                    f"**实例**: `{existing.display_name}` (`{existing.lifecycle_state}`)",
                    f"**OCID**: `{existing.id}`",
                ],
            )
            idle_forever(f"检测到已有 A1 实例 {existing.id}")
            return

        hit_rate_limit = False
        for ad in ads:
            if _stop_requested:
                return
            attempt += 1
            try:
                instance = launch_arm_instance(
                    compute_client,
                    settings,
                    ad,
                    subnet_id,
                    assign_ipv6,
                    image_id,
                    ocpus,
                    memory_gb,
                )
            except oci.exceptions.ServiceError as exc:
                category = classify_service_error(exc.status, exc.code, exc.message)
                if category == "capacity":
                    rate_limit_streak = 0
                    log(
                        "INFO",
                        f"第 {attempt} 次尝试 [{ad}] 无库存：{exc.message}",
                    )
                    continue
                if category == "rate_limit":
                    rate_limit_streak += 1
                    backoff = compute_backoff_seconds(rate_limit_streak)
                    log(
                        "WARN",
                        f"第 {attempt} 次尝试 [{ad}] 触发限流（连续 {rate_limit_streak} 次），退避 {backoff}s",
                    )
                    sleep_interruptible(backoff)
                    hit_rate_limit = True
                    break
                if category == "transient":
                    log(
                        "WARN",
                        f"第 {attempt} 次尝试 [{ad}] 临时服务异常 ({exc.status}/{exc.code})：{exc.message}",
                    )
                    sleep_interruptible(60)
                    continue
                error_detail = f"HTTP {exc.status} / {exc.code}: {exc.message}"
                log("ERROR", f"致命错误，停止申领：{error_detail}")
                notify_wecom(
                    settings.wecom_webhook_url,
                    "OCI ARM 自动申领遇到致命错误已暂停",
                    [
                        f"**区域**: `{settings.region}`",
                        f"**AD**: `{ad}`",
                        f"**错误**: `{error_detail}`",
                        "已切入待机态，排查后重启容器 `docker-oci-arm-claim`。",
                    ],
                )
                idle_forever(error_detail)
                return
            except Exception as exc:
                log("WARN", f"第 {attempt} 次尝试 [{ad}] 网络/未知异常：{exc}")
                sleep_interruptible(60)
                continue

            public_ip = fetch_public_ip(
                compute_client, vnet_client, settings.compartment_ocid, instance.id
            )
            log(
                "INFO",
                f"申领成功！ad={ad} id={instance.id} public_ip={public_ip}",
            )
            notify_wecom(
                settings.wecom_webhook_url,
                "OCI ARM 实例申领成功",
                [
                    f"**区域 / AD**: `{settings.region}` / `{ad}`",
                    f"**规格**: `{ocpus} OCPU / {memory_gb} GB`",
                    f"**公网 IP**: `{public_ip}`",
                    f"**OCID**: `{instance.id}`",
                    f"**尝试次数**: `{attempt}`",
                    "脚本已进入待机态，确认机器可用后可移除 `oci-arm-claim`。",
                ],
            )
            idle_forever(f"已成功创建实例 {instance.id}")
            return

        if not hit_rate_limit and not _stop_requested:
            wait_seconds = random.uniform(
                settings.interval_min_seconds, settings.interval_max_seconds
            )
            log("INFO", f"本轮结束，{wait_seconds:.1f}s 后继续下一轮")
            sleep_interruptible(wait_seconds)


def main() -> int:
    signal.signal(signal.SIGTERM, _handle_stop_signal)
    signal.signal(signal.SIGINT, _handle_stop_signal)
    try:
        settings = load_settings()
        run_claim_loop(settings)
    except StopRequested:
        return 0
    except TransientRetryExhausted as exc:
        reason = (
            f"{exc} 连续 {TRANSIENT_RETRY_MAX_ATTEMPTS} 次临时故障"
            f"（约 {TRANSIENT_RETRY_MAX_ATTEMPTS * TRANSIENT_RETRY_DELAY_SECONDS // 60} 分钟），退出等待 systemd 重拉"
        )
        log("ERROR", reason)
        notify_wecom(
            os.environ.get("WECOM_WEBHOOK_URL", "").strip(),
            "OCI ARM 自动申领因持续网络故障重启",
            [f"**说明**: `{reason}`"],
        )
        return 1
    except Exception as exc:
        log("ERROR", f"初始化失败：{exc}")
        webhook_url = os.environ.get("WECOM_WEBHOOK_URL", "").strip()
        notify_wecom(
            webhook_url,
            "OCI ARM 自动申领初始化失败",
            [f"**错误**: `{exc}`"],
        )
        idle_forever(f"初始化失败：{exc}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
