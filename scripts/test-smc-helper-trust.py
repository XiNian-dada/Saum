#!/usr/bin/env python3
"""Check native code identity and the installer verifier without launchd or SMC."""

import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent.parent
SMC = ROOT / "Sources/SaumSMC"
def detect_identity():
    explicit = os.environ.get("SAUM_CODESIGN_IDENTITY") or os.environ.get("SYSPULSE_CODESIGN_IDENTITY")
    if explicit:
        return explicit
    out = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"], text=True, capture_output=True).stdout
    for candidate in ("Saum Local Signing", "SysPulse Local Signing"):
        if f'"{candidate}"' in out:
            return candidate
    return "-"


IDENTITY = detect_identity()


def run(*arguments, **options):
    return subprocess.run(arguments, check=True, text=True, **options)


def sign(executable, identifier, *options):
    run("/usr/bin/codesign", "--force", "--options", "runtime", "--identifier", identifier,
        "--sign", IDENTITY, *options, executable, capture_output=True)


def sha256(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def check(directory):
    app = directory / "Signed Fixture.app"
    macos = app / "Contents/MacOS"
    macos.mkdir(parents=True)
    executable = macos / "Saum"
    helper = macos / "saum-smc"
    info = app / "Contents/Info.plist"
    main = directory / "main.swift"
    fixture = directory / "fixture.swift"
    sources = [SMC / file for file in [
        "SMCHelperIdentity.swift", "SMCHelperProtocol.swift", "MonotonicDeadline.swift"
    ]]

    main.write_text("""
import Darwin
import Foundation

if CommandLine.arguments.contains("--expect-rejection") {
    precondition(SMCHelperIdentity.currentAppCodeHash() == nil)
    precondition(SMCHelperIdentity.currentAppPublisherDigest() == nil)
    exit(0)
}

let hash = SMCHelperIdentity.currentAppCodeHash()!
let publisher = SMCHelperIdentity.currentAppPublisherDigest()!
var sockets: [Int32] = [-1, -1]
precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
let trust = SMCHelperIdentity(allowedUID: getuid(), codeHash: hash)!
precondition(trust.allowsConnection(sockets[0]))
precondition(!trust.allows(uid: getuid(), auditToken: { nil }))
let wrongHash = SMCHelperIdentity(allowedUID: getuid(), codeHash: String(repeating: "a", count: 40))!
precondition(!wrongHash.allowsConnection(sockets[0]))
let wrongUID = SMCHelperIdentity(allowedUID: getuid() == 501 ? 502 : 501, codeHash: hash)!
precondition(!wrongUID.allowsConnection(sockets[0]))

let publisherTrust = SMCHelperIdentity(allowedUID: getuid(), publisherDigest: publisher)!
precondition(publisherTrust.allowsConnection(sockets[0]))
let wrongPublisher = SMCHelperIdentity(allowedUID: getuid(), publisherDigest: String(repeating: "f", count: 64))!
precondition(!wrongPublisher.allowsConnection(sockets[0]))
let wrongPublisherUID = SMCHelperIdentity(allowedUID: getuid() == 501 ? 502 : 501, publisherDigest: publisher)!
precondition(!wrongPublisherUID.allowsConnection(sockets[0]))
print("\\(hash) \\(publisher)")
""")
    fixture.write_text('print("benign offline test fixture")')
    run("/usr/bin/swiftc", *sources, main, "-o", executable)
    run("/usr/bin/swiftc", fixture, "-o", helper)
    sign(helper, "saum-smc")
    bundle_info = {
        "CFBundlePackageType": "APPL",
        "CFBundleIdentifier": "com.leeinx.saum",
        "CFBundleExecutable": "Saum",
        "SaumSMCHelperSHA256": sha256(helper),
    }
    info.write_bytes(plistlib.dumps(bundle_info))
    run("/usr/bin/codesign", "--force", "--options", "runtime", "--identifier", "com.leeinx.saum",
        "--sign", "-", app, capture_output=True)
    run(executable, "--expect-rejection")
    entitlements = directory / "debug.plist"
    for unsafe_key in (
        "com.apple.security.get-task-allow",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.allow-dyld-environment-variables",
    ):
        entitlements.write_bytes(plistlib.dumps({
            "com.apple.security.personal-information.calendars": True,
            unsafe_key: True,
        }))
        sign(app, "com.leeinx.saum", "--entitlements", entitlements)
        run(executable, "--expect-rejection")

    shipped_entitlements = ROOT / "Packaging/Saum.entitlements"
    assert shipped_entitlements.is_file(), f"Missing {shipped_entitlements}"
    sign(app, "com.leeinx.saum", "--entitlements", shipped_entitlements)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)

    code_hash, reported_publisher = run(executable, capture_output=True).stdout.strip().split()
    assert re.fullmatch("[0-9a-f]{40}", code_hash)
    assert re.fullmatch("[0-9a-f]{64}", reported_publisher)

    # Verify a second distinct build (different cdhash) signed by the same publisher still passes publisher trust.
    v2_dir = directory / "v2"
    v2_dir.mkdir()
    main_v2 = v2_dir / "main.swift"
    main_v2.write_text(f"""
import Darwin
import Foundation

let v2Hash = SMCHelperIdentity.currentAppCodeHash()!
precondition(v2Hash != "{code_hash}")
var sockets: [Int32] = [-1, -1]
precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
let publisherTrust = SMCHelperIdentity(allowedUID: getuid(), publisherDigest: "{reported_publisher}")!
precondition(publisherTrust.allowsConnection(sockets[0]))
let staleBuildTrust = SMCHelperIdentity(allowedUID: getuid(), codeHash: "{code_hash}")!
precondition(!staleBuildTrust.allowsConnection(sockets[0]))
""")
    executable_v2 = directory / "SaumV2"
    run("/usr/bin/swiftc", *sources, main_v2, "-o", executable_v2)
    sign(executable_v2, "com.leeinx.saum", "--entitlements", shipped_entitlements)
    run(executable_v2)
    print("PASS  hardened live identity (publisher-pinned across rebuilds + shipped privacy entitlements), kernel peer token, wrong UID/publisher/hash, ad hoc, unsafe entitlements")

    run("/usr/bin/codesign", "--display", "--extract-certificates=leaf", app,
        cwd=directory, capture_output=True)
    publisher = sha256(directory / "leaf0")
    assert publisher == reported_publisher, f"Leaf mismatch: {publisher} != {reported_publisher}"
    helper_dir = directory / "tools"
    service_dir = directory / "services"
    helper_dir.mkdir()
    service_dir.mkdir()
    publisher_file = helper_dir / "com.leeinx.saum.smc-publisher"
    publisher_file.write_text(publisher + "\n")

    # Use the production renderer and verifier, pointing the protected-path
    # checks at private test directories owned by this unprivileged process.
    # Never emit launchd or one-shot invocation commands.
    installer = (ROOT / "Sources/SaumCore/SMCHelperInstallation.swift").read_text()
    installer = installer[:installer.index("    static func verifyVersion(")] + "}\n"
    installer = (installer.replace("import SaumSMC\n", "")
                  .replace("/Library/PrivilegedHelperTools", str(helper_dir))
                  .replace("/Library/LaunchDaemons", str(service_dir))
                  .replace("for dir in / /Library '", "for dir in '")
                  .replace(')" = 0 ]', f')" = {os.getuid()} ]'))
    renderer_source = directory / "verification.swift"
    renderer_source.write_text(installer)
    protocol_fixture = directory / "SMCHelperProtocol.swift"
    protocol_fixture.write_text((SMC / protocol_fixture.name).read_text()
                                .replace("/Library/PrivilegedHelperTools", str(helper_dir))
                                .replace("/Library/LaunchDaemons", str(service_dir)))
    main.write_text("""
print(SMCHelperInstallation.shellCommand(
    SMCHelperInstallation.prepareVerifiedHelper + "\\nprintf 'verified\\\\n'\\n",
    arguments: Array(CommandLine.arguments.dropFirst())
))
""")
    renderer = directory / "render"
    run("/usr/bin/swiftc", *(path for path in sources if path.name != protocol_fixture.name),
        protocol_fixture, renderer_source, main, "-o", renderer)

    def verify(label, requested_hash=code_hash, rejection="SAUM_HELPER_SIGNATURE"):
        shell = run(renderer, app, requested_hash, capture_output=True).stdout
        run("/bin/sh", "-n", "-c", shell)
        result = subprocess.run(["/bin/sh", "-c", shell], capture_output=True, text=True, timeout=10)
        assert not list(helper_dir.glob(".saum.*")), "Leaked verifier staging directory"
        if rejection is None:
            assert result.returncode == 0 and result.stdout.strip() == "verified", result.stderr
        else:
            assert result.returncode == 1 and rejection in result.stderr, result
            assert result.stdout.strip() != "verified"
        print(f"PASS  {label}")

    verify("trusted staged release", rejection=None)
    verify("wrong app code hash", requested_hash="a" * 40)
    publisher_file.write_text("f" * 64 + "\n")
    verify("different enrolled publisher")
    publisher_file.write_text(publisher + "\n")

    original_helper = helper.read_bytes()
    fixture.write_text('print("second benign offline test fixture")')
    run("/usr/bin/swiftc", fixture, "-o", helper)
    sign(helper, "saum-smc")
    verify("different helper signed by the same publisher")
    helper.unlink()
    helper.symlink_to(fixture)
    verify("symlink helper source", rejection="SAUM_HELPER_STAGE")
    helper.unlink()
    os.mkfifo(helper)
    verify("non-regular helper source", rejection="SAUM_HELPER_STAGE")
    helper.unlink()
    helper.write_bytes(original_helper)
    bundle_info["SaumSMCHelperSHA256"] = "a" * 64
    info.write_bytes(plistlib.dumps(bundle_info))
    verify("edited sealed Info.plist")
    bundle_info["SaumSMCHelperSHA256"] = sha256(helper)
    info.write_bytes(plistlib.dumps(bundle_info))
    verify("restored staged release", rejection=None)

    legacy_publisher_file = helper_dir / "com.bernard.syspulse.smc-publisher"
    publisher_file.unlink()
    legacy_publisher_file.write_text(publisher + "\n")
    verify("legacy SysPulse publisher fallback", rejection=None)
    publisher_file.write_text("f" * 64 + "\n")
    verify("primary publisher takes precedence over legacy fallback")
    publisher_file.unlink()
    legacy_publisher_file.unlink()
    verify("missing both publisher pins", rejection="SAUM_HELPER_PUBLISHER")


if __name__ == "__main__":
    if os.geteuid() == 0 or IDENTITY == "-":
        raise SystemExit("Run as a regular user with a certificate-backed codesigning identity.")
    with tempfile.TemporaryDirectory(prefix="saum-helper-trust-") as temporary_directory:
        check(Path(temporary_directory))
