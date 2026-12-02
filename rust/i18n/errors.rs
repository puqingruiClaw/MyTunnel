use super::Lang;

// Model, import and SSH errors use stable strings internally. Translate only at
// the presentation boundary so OS details and user-provided names stay intact.
const ERRORS: &[(&str, &str)] = &[
    (
        "请选择 MyTunnel 正在使用的配置文件以外的位置",
        "Choose a different file from MyTunnel's active configuration",
    ),
    (
        "请选择 MyTunnel 导出的 JSON 文件",
        "Choose a MyTunnel JSON export file",
    ),
    (
        "隧道导出文件不能包含钥匙串引用",
        "A tunnel export cannot contain Keychain references",
    ),
    ("配置标识无效", "Invalid profile ID"),
    ("请填写配置名称", "A profile name is required"),
    (
        "请填写主机名、SSH 别名或 IP 地址",
        "Enter a hostname, SSH alias or IP address",
    ),
    ("SSH 用户名无效", "Invalid SSH username"),
    (
        "SSH 端口范围为 1 至 65535",
        "SSH port must be between 1 and 65535",
    ),
    ("跳板主机配置无效", "Invalid ProxyJump chain"),
    ("文件路径无效", "Invalid file path"),
    ("钥匙串账户无效", "Invalid Keychain account"),
    (
        "请添加转发规则或选择 SSH 配置文件",
        "Add a forward or select an SSH configuration file",
    ),
    ("转发监听地址无效", "Invalid forwarding bind address"),
    (
        "SOCKS 监听端口不能为 0",
        "Dynamic forwards require a nonzero listening port",
    ),
    (
        "转发规则需要目标主机和非零端口",
        "A forwarding target host and nonzero port are required",
    ),
    (
        "配置已被其他程序修改，请重新载入后再保存。",
        "Profiles changed on disk. Reload before saving.",
    ),
    ("配置标识重复", "Duplicate profile ID"),
    ("保存前请先载入配置", "Load profiles before saving"),
    ("找不到用户主目录", "Missing home directory"),
    (
        "SSH 配置路径必须是 UTF-8",
        "SSH configuration path is not UTF-8",
    ),
    (
        "请选择普通 SSH 配置文件",
        "SSH configuration must be a regular file",
    ),
    (
        "SSH 配置中的引号或转义不完整",
        "Unterminated SSH configuration token",
    ),
    ("SSH Include 路径包含空字符", "NUL in SSH include"),
    ("文件名包含空字符", "NUL in filename"),
    (
        "请选择旧版 MyTunnel 的 store.sqlite",
        "Select the legacy MyTunnel store.sqlite file",
    ),
    (
        "请退出旧版 Swift 应用，待写入完成后再导入",
        "Close the Swift app so pending database writes are checkpointed, then import again",
    ),
    (
        "旧数据库在导入期间发生变化，请退出旧版 Swift 应用后重试。",
        "The legacy store changed during import. Close the Swift app and retry.",
    ),
    (
        "无法读取此 MyTunnel SwiftData 数据库，请检查数据库格式。",
        "Unsupported or unreadable MyTunnel SwiftData store; original configuration was left intact",
    ),
    ("旧版 UUID 不受支持", "Unsupported legacy UUID"),
    ("旧隧道缺少 SSH 主机", "The saved tunnel has no SSH host"),
    ("缺少 SSH 用户名", "Missing SSH user"),
    ("缺少 SSH 端口", "Missing SSH port"),
    (
        "导入前请单独设置键盘交互认证",
        "Configure keyboard-interactive authentication separately before importing",
    ),
    ("缺少钥匙串账户引用", "Missing Keychain account reference"),
    (
        "公钥认证配置缺少私钥文件",
        "Public-key profile has no identity file",
    ),
    ("未知的主机密钥策略", "Unknown host key policy"),
    (
        "请在 SSH 配置中为每个跳板主机单独指定 IdentityFile",
        "Per-hop credentials require an SSH config Host with its own IdentityFile",
    ),
    ("旧版私钥文件 URL 无效", "Invalid legacy identity file URL"),
    (
        "私钥文件路径中的转义无效",
        "Invalid escaped identity file path",
    ),
    ("SwiftData 数据块无效", "Invalid SwiftData blob"),
    (
        "SwiftData 数据无效或使用了不支持的外部存储",
        "Unsupported external or invalid SwiftData payload",
    ),
    (
        "系统通知需要从 MyTunnel.app 启动",
        "Launch MyTunnel.app to enable system notifications",
    ),
    (
        "请输入一行有效的密码或私钥口令",
        "Enter a single-line password or key passphrase",
    ),
    (
        "仅可清理新版创建的钥匙串引用",
        "Only Keychain entries created by this version can be removed",
    ),
    ("编辑窗口已关闭", "The editor is closed"),
    (
        "此隧道已更改。请取消编辑，重新打开最新配置。",
        "This tunnel has changed. Cancel and reopen the latest profile.",
    ),
    (
        "SSH 主机密钥未知或已更改，请核对 known_hosts",
        "SSH host key is unknown or has changed; verify it in known_hosts",
    ),
    (
        "SSH 主机密钥已更改，请核对 known_hosts",
        "SSH host key has changed; verify it in known_hosts",
    ),
    ("SSH 主机密钥验证失败", "SSH host key verification failed"),
    (
        "SSH 认证或访问被拒绝",
        "SSH authentication or access was denied",
    ),
    ("SSH 认证失败", "SSH authentication failed"),
    ("无法载入 SSH 私钥", "Cannot load the SSH identity"),
    ("OpenSSH 配置无效", "Invalid OpenSSH configuration"),
    (
        "OpenSSH 拒绝了文件访问权限",
        "OpenSSH rejected file permissions",
    ),
    (
        "SSH 协商失败，双方没有共同支持的算法",
        "SSH negotiation failed: no matching algorithm",
    ),
    (
        "SSH 配置或私钥无效",
        "Invalid SSH configuration or identity",
    ),
    ("SSH 转发参数无效", "Invalid SSH forwarding specification"),
    ("转发端口已被占用", "Forwarding port is already in use"),
    (
        "OpenSSH 拒绝了转发请求",
        "OpenSSH rejected a forwarding request",
    ),
    (
        "无法绑定本地转发端口",
        "Cannot bind the local forwarding port",
    ),
    ("服务器拒绝了远程转发", "Server refused remote forwarding"),
    ("无法读取 SSH 配置", "Cannot read SSH configuration"),
    ("SSH 连接被拒绝", "SSH connection refused"),
    ("SSH 连接超时", "SSH connection timed out"),
    ("无法解析 SSH 主机名", "SSH hostname could not be resolved"),
    ("网络不可达", "Network is unreachable"),
    ("SSH 连接已关闭", "SSH connection closed"),
    ("建立 SSH 连接超时", "SSH setup timed out"),
    (
        "OpenSSH 未能建立全部转发",
        "OpenSSH could not establish all requested forwards",
    ),
    (
        "此主机未配置端口转发规则",
        "No port forwarding rules were configured for this host",
    ),
    ("无法监控分配的端口", "Cannot monitor allocated ports"),
    (
        "无法启动 OpenSSH 转发请求",
        "Cannot launch OpenSSH forwarding request",
    ),
    (
        "无法分配本地转发端口",
        "Cannot allocate local forwarding port",
    ),
    ("无法读取本地转发端口", "Cannot read local forwarding port"),
    ("无法监控 SSH 进程", "Cannot monitor SSH process"),
    ("无法回收 SSH 进程", "Cannot reap SSH process"),
];

const PREFIXES: &[(&str, &str)] = &[
    ("导出隧道失败：", "Export tunnels: "),
    ("读取隧道导出文件失败：", "Read tunnel export: "),
    ("隧道导出文件格式有误：", "Invalid tunnel export: "),
    (
        "不支持的隧道导出格式版本：",
        "Unsupported tunnel export version ",
    ),
    ("无法保存语言偏好：", "Save language preference: "),
    (
        "无法保存到登录钥匙串：",
        "Cannot save to the login Keychain: ",
    ),
    ("无法清理钥匙串条目：", "Cannot remove the Keychain entry: "),
    (
        "无法创建 SSH 控制目录：",
        "Cannot create private SSH control directory: ",
    ),
    ("无法启动 OpenSSH：", "Cannot start OpenSSH: "),
    ("读取配置失败：", "Read profiles: "),
    ("读取配置文档失败：", "Read profile document: "),
    ("不支持的配置版本：", "Unsupported profile version "),
    ("无法打开配置锁：", "Open profiles lock: "),
    ("无法锁定配置：", "Lock profiles: "),
    ("保存配置失败：", "Save profiles: "),
    ("打开 SSH 配置失败：", "Open SSH configuration: "),
    ("读取 SSH Include 失败：", "Read SSH include: "),
    ("读取 SSH 配置失败：", "Read SSH configuration: "),
    ("打开旧数据库失败：", "Open legacy store: "),
    ("读取旧数据库失败：", "Read legacy store: "),
    ("解析旧隧道失败：", "Cannot decode legacy tunnels: "),
];

fn fixed(message: &str, language: Lang) -> Option<&'static str> {
    ERRORS
        .iter()
        .find(|(zh, en)| message == *zh || message == *en)
        .map(|(zh, en)| language.choose(zh, en))
}

pub fn error_text(message: &str, language: Lang) -> String {
    if let Some(base) = message.strip_suffix("；新建的钥匙串记录清理失败") {
        return format!(
            "{}{}",
            error_text(base, language),
            language.choose(
                "；新建的钥匙串记录清理失败",
                ". The new Keychain entry could not be removed."
            )
        );
    }
    if let Some(text) = fixed(message, language) {
        return text.into();
    }
    for &(zh, en) in PREFIXES {
        if let Some(detail) = message
            .strip_prefix(en)
            .or_else(|| message.strip_prefix(zh))
        {
            return format!("{}{detail}", language.choose(zh, en));
        }
    }
    if let Some(import) = message.strip_prefix("Cannot import ")
        && let Some((name, reason)) = import.rsplit_once(": ")
    {
        let detail = fixed(reason, language).unwrap_or(reason);
        return match language {
            Lang::Zh => format!("无法导入 {name}：{detail}"),
            Lang::En => message.into(),
        };
    }
    if let Some((name, detail)) = message.rsplit_once(": ")
        && let Some(text) = fixed(detail, language)
    {
        return format!("{name}: {text}");
    }
    message.into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn errors_keep_profile_names_and_external_details() {
        assert_eq!(
            error_text("Cannot import 主机: A: Missing SSH user", Lang::Zh),
            "无法导入 主机: A：缺少 SSH 用户名"
        );
        assert_eq!(
            error_text("无法保存到登录钥匙串：未知 / 中文", Lang::En),
            "Cannot save to the login Keychain: 未知 / 中文"
        );
        assert_eq!(
            error_text("unrecognized failure", Lang::Zh),
            "unrecognized failure"
        );
    }
}
