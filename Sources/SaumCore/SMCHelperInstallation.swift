import Foundation
import SaumSMC

enum SMCHelperInstallation {
    static let publisherPath = "/Library/PrivilegedHelperTools/com.leeinx.saum.smc-publisher"
    static let legacyPublisherPath = "/Library/PrivilegedHelperTools/com.bernard.syspulse.smc-publisher"
    static let legacyHelperLabel = "com.bernard.syspulse.smc-helper"
    static let legacyHelperPlistPath = "/Library/LaunchDaemons/com.bernard.syspulse.smc-helper.plist"
    static let legacyHelperBinaryPath = "/Library/PrivilegedHelperTools/com.bernard.syspulse.smc-helper"
    static let legacyHelperSocketPath = "/Library/PrivilegedHelperTools/com.bernard.syspulse.smc.sock"
    static let legacyHelperLockPath = "/Library/PrivilegedHelperTools/com.bernard.syspulse.smc-lock"
    private static let helperDirectory = "/Library/PrivilegedHelperTools"
    private static let serviceDirectory = "/Library/LaunchDaemons"

    // Only the fixed script goes through the privileged shell. Bundle paths,
    // requirements, and commands are passed as separately quoted arguments.
    static func shellCommand(_ script: String, arguments: [String]) -> String {
        let worker = "set -eu\n" + protectedPaths + "\n" + script
        return (["/usr/bin/env", "-i", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C",
                 "/bin/sh", "-c", lockPrelude, "saum-lock", worker] + arguments)
            .map(shellQuote).joined(separator: " ")
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // The lock spans installation and removal; it is never created under a
    // writeable parent. The worker inherits a clean environment and root umask.
    private static let lockPrelude = """
    set -eu
    umask 077
    \(protectedPaths)
    cd /
    lock='\(SMCHelperProtocol.helperLockPath)'
    if [ -e "$lock" ] || [ -L "$lock" ]; then
        [ -f "$lock" ] && is_protected "$lock" || fail SAUM_HELPER_PATH
    fi
    worker="$1"
    shift
    exec /usr/bin/lockf -k -t 8 "$lock" /bin/sh -c "$worker" saum "$@"
    """

    static let protectedPaths = """
    fail() { printf '%s\\n' "$1" >&2; exit 1; }
    is_protected() {
        [ ! -L "$1" ] || return 1
        unsafe=$(/usr/bin/find "$1" -maxdepth 0 \\( -perm +022 -o -acl \\) -print) || return 1
        [ -z "$unsafe" ] && [ "$(/usr/bin/stat -f '%u' "$1")" = 0 ]
    }
    for dir in / /Library '\(helperDirectory)' '\(serviceDirectory)'; do
        [ -d "$dir" ] && is_protected "$dir" || fail SAUM_HELPER_PATH
    done
    """

    static let prepareVerifiedHelper = """
    bundle="$1"
    app_hash="$2"
    publisher_file='\(publisherPath)'
    legacy_publisher_file='\(legacyPublisherPath)'
    migrated_publisher=0
    if [ -e "$publisher_file" ] || [ -L "$publisher_file" ]; then
        :
    elif [ -e "$legacy_publisher_file" ] || [ -L "$legacy_publisher_file" ]; then
        publisher_file="$legacy_publisher_file"
        migrated_publisher=1
    fi
    [ -f "$publisher_file" ] && is_protected "$publisher_file" &&
        [ "$(/usr/bin/stat -f '%l:%z' "$publisher_file")" = '1:65' ] || fail SAUM_HELPER_PUBLISHER
    IFS= read -r publisher < "$publisher_file" || fail SAUM_HELPER_PUBLISHER
    printf '%s\\n' "$publisher" | /usr/bin/grep -Eq '^[0-9a-f]{64}$' || fail SAUM_HELPER_PUBLISHER
    [ "${#app_hash}" -eq 40 ] && printf '%s\\n' "$app_hash" | /usr/bin/grep -Eq '^[0-9a-f]{40}$' ||
        fail SAUM_HELPER_SIGNATURE

    stage=$(/usr/bin/mktemp -d '\(helperDirectory)/.saum.XXXXXXXX') || fail SAUM_HELPER_STAGE
    cleanup() {
        /bin/rm -f "$stage/App.app/Contents/Info.plist" "$stage/App.app/Contents/MacOS/Saum" \\
            "$stage/helper" "$stage/service.plist" "$stage/publisher"
        /usr/bin/find "$stage/certificates" -maxdepth 1 -type f -name 'leaf[0-9]*' -delete 2>/dev/null || :
        /bin/rmdir "$stage/certificates" 2>/dev/null || :
        /bin/rmdir "$stage/App.app/Contents/MacOS" "$stage/App.app/Contents" "$stage/App.app" "$stage" 2>/dev/null || :
    }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    app="$stage/App.app"
    /bin/mkdir -p "$app/Contents/MacOS" "$stage/certificates" || fail SAUM_HELPER_STAGE
    ulimit -f 131072 || fail SAUM_HELPER_STAGE
    copy_file() {
        # Inspect the opened descriptor. A last-moment symlink or FIFO at the
        # source cannot redirect a root write or stall the installer.
        /bin/zsh -f -c '
            set -eu
            zmodload zsh/system
            sysopen -r -o nofollow,nonblock -u fd "$1"
            [[ -f /dev/fd/$fd ]]
            /bin/cat <&$fd > "$2"
        ' saum-copy "$1" "$2" || fail SAUM_HELPER_STAGE
        /bin/chmod -N "$2" && /bin/chmod "$3" "$2" || fail SAUM_HELPER_STAGE
    }
    copy_file "$bundle/Contents/Info.plist" "$app/Contents/Info.plist" 0600
    copy_file "$bundle/Contents/MacOS/Saum" "$app/Contents/MacOS/Saum" 0700
    copy_file "$bundle/Contents/MacOS/saum-smc" "$stage/helper" 0700

    # Info.plist occupies a signed code slot even with ordinary resources excluded.
    # The sealed SHA-256 metadata binds the helper's exact bytes and all slices
    # to this release, including when the signing certificate is used for updates.
    cd "$stage/certificates"
    # This packaging workflow distributes a native, single-architecture
    # binary. Use the same slice for signature checking, leaf extraction
    # and the runtime hash; a mixed-publisher universal app must fail.
    magic=$(/usr/bin/od -An -N4 -tx1 "$app/Contents/MacOS/Saum" | /usr/bin/tr -d '[:space:]')
    [ "$magic" = cffaedfe ] || fail SAUM_HELPER_SIGNATURE
    /usr/bin/codesign --verify --strict --ignore-resources \\
        -R="identifier \\"\(SMCHelperIdentity.appIdentifier)\\" and cdhash H\\"$app_hash\\"" "$app" ||
        fail SAUM_HELPER_SIGNATURE
    /usr/bin/codesign --display --extract-certificates=leaf "$app" 2>/dev/null || fail SAUM_HELPER_SIGNATURE
    leaf_digest=$(/usr/bin/shasum -a 256 leaf0) || fail SAUM_HELPER_SIGNATURE
    [ "${leaf_digest%% *}" = "$publisher" ] || fail SAUM_HELPER_SIGNATURE
    helper_digest=$(/usr/bin/shasum -a 256 "$stage/helper") || fail SAUM_HELPER_SIGNATURE
    sealed_digest=$(/usr/libexec/PlistBuddy -c 'Print :SaumSMCHelperSHA256' "$app/Contents/Info.plist") ||
        fail SAUM_HELPER_SIGNATURE
    [ "${helper_digest%% *}" = "$sealed_digest" ] || fail SAUM_HELPER_SIGNATURE
    /usr/bin/codesign --verify --strict -R='identifier "saum-smc"' "$stage/helper" || fail SAUM_HELPER_SIGNATURE
    """

    private static let serviceLifecycle = """
    service='system/\(SMCHelperProtocol.helperLabel)'
    plist='\(SMCHelperProtocol.helperPlistPath)'
    executable='\(SMCHelperProtocol.helperBinaryPath)'
    old_socket='\(SMCHelperProtocol.legacySocketPath)'
    socket='\(SMCHelperProtocol.helperSocketPath)'
    legacy_service='system/\(legacyHelperLabel)'
    legacy_plist='\(legacyHelperPlistPath)'
    legacy_executable='\(legacyHelperBinaryPath)'
    legacy_socket='\(legacyHelperSocketPath)'
    legacy_lock='\(legacyHelperLockPath)'
    stop_service_unit() {
        if /bin/launchctl print "$1" >/dev/null 2>&1; then
            /bin/launchctl bootout "$1" || fail SAUM_HELPER_STOP
        else
            [ "$?" = 113 ] || fail SAUM_HELPER_STOP
        fi
    }
    stop_service() {
        stop_service_unit "$service"
    }
    cleanup_legacy_service() {
        stop_service_unit "$legacy_service"
        for legacy_item in "$legacy_plist" "$legacy_executable" "$legacy_socket" "$legacy_lock"; do
            if [ -e "$legacy_item" ] || [ -L "$legacy_item" ]; then
                /bin/rm -f "$legacy_item" || fail SAUM_HELPER_STOP
            fi
        done
    }
    """

    // Installer builds the service definition in the root-only stage and
    // finalizes both payloads before the first potential call to bootstrap.
    static let install: String = {
        // Only the two validated fields are expanded by the protected shell.
        let tokenPublisher = String(repeating: "b", count: 64)
        let tokenUID: UInt32 = 4294967294
        let plist = SMCHelperProtocol.generateLaunchDaemonPlist(allowedUID: tokenUID, publisherDigest: tokenPublisher)!
            .replacingOccurrences(of: "<string>\(tokenUID)</string>", with: "<string>$install_uid</string>")
            .replacingOccurrences(of: "<string>\(tokenPublisher)</string>", with: "<string>$publisher</string>")
        return prepareVerifiedHelper + "\n" + serviceLifecycle + "\n" + """
        install_uid="$3"
        case "$install_uid" in ''|0*|*[!0-9]*) fail SAUM_HELPER_STAGE ;; esac
        [ "${#install_uid}" -le 10 ] && [ "$install_uid" -lt 4294967295 ] || fail SAUM_HELPER_STAGE
        /bin/cat > "$stage/service.plist" <<EOF
        \(plist)
        EOF
        /usr/bin/plutil -lint "$stage/service.plist" >/dev/null || fail SAUM_HELPER_STAGE
        /bin/chmod 0644 "$stage/service.plist" && /bin/chmod 0755 "$stage/helper" || fail SAUM_HELPER_STAGE
        for destination in "$executable" "$plist"; do
            if [ -e "$destination" ] || [ -L "$destination" ]; then
                [ -f "$destination" ] && is_protected "$destination" || fail SAUM_HELPER_INSTALL
            fi
        done
        if [ "${migrated_publisher:-0}" = 1 ]; then
            if [ -e '\(publisherPath)' ] || [ -L '\(publisherPath)' ]; then
                [ -f '\(publisherPath)' ] && is_protected '\(publisherPath)' || fail SAUM_HELPER_INSTALL
            else
                printf '%s\\n' "$publisher" > "$stage/publisher" || fail SAUM_HELPER_STAGE
                /bin/chmod 0644 "$stage/publisher" || fail SAUM_HELPER_STAGE
                /bin/mv -fh "$stage/publisher" '\(publisherPath)' || fail SAUM_HELPER_INSTALL
            fi
        fi
        stop_service
        cleanup_legacy_service
        # Take the old definition out of service before either replacement.
        # A failed or interrupted update cannot restore the legacy job at boot.
        /bin/rm -f "$plist" "$old_socket" "$socket" || fail SAUM_HELPER_STOP
        /bin/mv -fh "$stage/helper" "$executable" || fail SAUM_HELPER_INSTALL
        /bin/mv -fh "$stage/service.plist" "$plist" || fail SAUM_HELPER_INSTALL
        if ! /bin/launchctl bootstrap system "$plist"; then
            /bin/rm -f "$plist" || fail SAUM_HELPER_INSTALL
            stop_service
            fail SAUM_HELPER_START
        fi
        """
    }()

    static let uninstall = serviceLifecycle + "\n" + """
    stop_service
    cleanup_legacy_service
    /bin/rm -f "$plist" "$executable" "$old_socket" "$socket" || fail SAUM_HELPER_STOP
    """

    static let invoke = prepareVerifiedHelper + "\n" + """
    shift 2
    "$stage/helper" "$@"
    """

    static func verifyVersion(
        ping: () async -> Result<String, ActionError>,
        language: AppLanguage
    ) async -> Result<Void, ActionError> {
        switch await ping() {
        case .success(SMCHelperProtocol.currentProtocolVersion):
            return .success(())
        case .success(let version):
            return .failure(.executionFailed(L10n.format("error.helper.version_fmt", language: language, version)))
        case .failure:
            return .failure(.executionFailed(L10n.string("error.helper.unexpected_health", language: language)))
        }
    }

    static func hasEnrolledPublisher(fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: publisherPath) || fileManager.fileExists(atPath: legacyPublisherPath)
    }
}
