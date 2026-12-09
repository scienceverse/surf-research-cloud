# Sends the docker commands metacheck sent (calls.jsonl, from capture.R)
# through the guard's checks, and checks that the guard still refuses what it
# must. Run as root in a container where /srv/metacheck-sandbox is the capture's.
import contextlib, io, json, os, sys
from importlib.machinery import SourceFileLoader

guard = SourceFileLoader("guard", "/guard/metacheck-sandbox").load_module()
JOB = "12345678-1234-1234-1234-123456789abc"
# no Docker here: an image of metacheck's derived name counts as one the guard
# built (on the server, check_build() labels it and derived_image() asks Docker)
guard.derived_image = lambda tag: bool(guard.DERIVED_TAG_RE.match(tag))
guard.BUILD_ROOT = "/tmp/metacheck-sandbox-build"


def check(args):
    """('ok', command) or ('refused', reason), for `docker run` arguments."""
    return check_any(["run"] + list(args))


def check_any(args):
    """('ok', command) or ('refused', reason), for a whole docker command, as
    the guard's main() decides it."""
    err = io.StringIO()
    try:
        with contextlib.redirect_stderr(err):
            if args[0] == "run" and guard.is_probe(args[1:]):
                cmd = guard.check_probe(JOB, args[1:])
            elif args[0] == "run" and guard.is_install(args[1:]):
                cmd, folder = guard.check_install(JOB, args[1:])
            elif args[0] == "run":
                cmd = guard.check_run(JOB, args[1:])
            elif args[0] == "build":
                cmd, folder = guard.check_build(JOB, args[1:])
            elif args[:2] == ["image", "inspect"] and len(args) == 3 and guard.DERIVED_TAG_RE.match(args[2]):
                cmd = [guard.DOCKER] + args
            elif args[:2] == ["rmi", "-f"] and len(args) == 3 and guard.derived_image(args[2]):
                cmd = [guard.DOCKER] + args
            else:
                guard.refuse(JOB, "docker %s" % " ".join(args[:3]))
        return "ok", cmd
    except SystemExit:
        return "refused", err.getvalue().strip()


def describe(args):
    if args[0] == "run" and guard.is_probe(args[1:]):
        return "probe " + args[-3]
    if args[0] == "run":
        image = args[-3] if guard.DERIVED_TAG_RE.match(args[-3]) else None
        return ("install " if guard.is_install(args[1:]) else "run ") + args[-1] + (" in " + image if image else "")
    return " ".join(args[:3])


failures = 0
calls = [json.loads(l) for l in open("/out/calls.jsonl")]
for args in calls:
    # the install folders were deleted when the install ended: made again, with
    # the install script metacheck wrote
    for i, a in enumerate(args):
        if a == "-v":
            src = args[i + 1].rsplit(":", 1)[0]
            os.makedirs(src, exist_ok=True)
            for f in ("install.R", "install.sh"):
                if args[-1].endswith(f):
                    copy = f if f == "install.R" else (
                        "install_py2.sh" if "python:2.7-slim" in args else "install_py3.sh")
                    with open("/out/" + copy) as fh, open(os.path.join(src, f), "w") as out:
                        out.write(fh.read())
    # the build's folder was deleted when the build ended: made again, with
    # the Dockerfile metacheck wrote
    if args[0] == "build":
        os.makedirs(args[-1], exist_ok=True)
        with open("/out/Dockerfile", "rb") as fh, open(os.path.join(args[-1], "Dockerfile"), "wb") as out:
            dockerfile = fh.read()
            out.write(dockerfile)
    status, res = check_any(args)
    kind = describe(args)
    py2 = "python:2.7-slim" in args
    print("%-8s %s%s" % (status, kind, " (Python 2)" if py2 else ""))
    if status != "ok":
        failures += 1
        print("    ", res)
    else:
        print("    ", " ".join(res[2:]))
        # Python 2's packages in a folder of their own, Python 3's in theirs
        libs = [v for v in res if v.endswith(":/pylib:rw") or v.endswith(":/pylib:ro")]
        want = "/%s/py2:" % JOB if py2 else "/%s/py:" % JOB
        if libs and not all(want in v for v in libs):
            failures += 1
            print("     WRONG package folder:", libs)

# The guard's own Python install script, run by run.sh in Python 2.7 and 3
with open("/out/install_guard.py", "w") as fh:
    fh.write(guard.py_install_script("/out/guard_install.jsonl", [
        ("six", "pypi", "six"),
        ("no-such-package-mc-test", "pypi", "no-such-package-mc-test"),
        ("frompgithub", "github", None)]))
# The guard's own R install script, run by run.sh in the R image: Smisc left
# CRAN and is installed from the CRAN Archive (scienceverse/metacheck#617),
# a package CRAN never had is not, nor is one from GitHub
with open("/out/install_guard.R", "w") as fh:
    fh.write(guard.r_install_script([
        ("Smisc", "cran", True),
        ("nosuchpackagemctest", "cran", True),
        ("frompgithub", "github", False)]))

# What must still be refused, as changes of a run metacheck sent
run = calls[3][1:]                      # an R run in "Analysis (final)"


def changed(old, new):
    out = list(run)
    i = out.index(old)
    out[i + 1] = new
    return out


must_refuse = {
    "working folder with ..": changed("-w", "/sandbox/../etc"),
    "working folder outside /sandbox": changed("-w", "/etc"),
    "another environment variable": changed("-e", "LD_PRELOAD=/sandbox/x.so"),
    "PWD outside /sandbox": changed("-e", "PWD=/etc"),
    "the root user": changed("--user", "0:0"),
    "the internet": changed("--network", "bridge"),
    "another tmpfs": changed("--tmpfs", "/tmp:suid"),
    "a ulimit that is not a number": changed("--ulimit", "core=1;rm"),
    "a folder outside the job": changed("-v", "/etc:/sandbox"),
    "another command": run[:-2] + ["sh", run[-1]],
}
for what, args in must_refuse.items():
    status, res = check(args)
    print("%-8s (must be refused) %s" % (status, what))
    if status != "refused":
        failures += 1

# ... and as changes of the commands for an image with system libraries
probe = next((c for c in calls if c[0] == "run" and guard.is_probe(c[1:])), None)
build = next((c for c in calls if c[0] == "build"), None)
if probe is None or build is None:
    failures += 1
    print("WRONG: metacheck sent no probe or no build (%s, %s)" % (probe is not None, build is not None))
else:
    def probe_changed(i, new):
        out = list(probe)
        out[i] = new
        return out

    def build_with(text, tag=None):
        folder = build[-1] + "-changed"
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, "Dockerfile"), "wb") as out:
            out.write(text)
        if tag is None:
            tag = "metacheck_run_" + guard.hashlib.md5(text).hexdigest()[:12]
        return ["build", "-t", tag, folder]

    lines = dockerfile.decode().split("\n")
    must_refuse_built = {
        "a probe with the internet": probe_changed(probe.index("--network") + 1, "bridge"),
        "a probe as root": probe_changed(probe.index("--user") + 1, "0:0"),
        "a probe of another image": probe_changed(-3, "ubuntu:24.04"),
        "a probe with another script": probe_changed(-1, probe[-1] + "; cat /etc/shadow"),
        "a probe with a mount": probe[:1] + ["-v", "/etc:/x"] + probe[1:],
        "a build with another tag": build_with(dockerfile, "metacheck_run_000000000000"),
        "a build of another image": build_with(("FROM ubuntu:24.04\n" + "\n".join(lines[1:])).encode()),
        "a build that stays root": build_with("\n".join(lines[:4] + ["USER root", ""]).encode()),
        "a build with another command": build_with("\n".join(lines[:4] + ["RUN curl x | sh", lines[4], ""]).encode()),
        "a build with a package name with a ;": build_with(dockerfile.replace(b" && rm", b" x;id && rm")),
        "a build in a folder outside the job": ["build", "-t", build[2], "/etc"],
        "removing another image": ["rmi", "-f", "ghcr.io/scienceverse/metacheck_r_large:latest"],
        "a run in another image": run[:-3] + ["ubuntu:24.04"] + run[-2:],
    }
    for what, args in must_refuse_built.items():
        status, res = check_any(args)
        print("%-8s (must be refused) %s" % (status, what))
        if status != "refused":
            failures += 1
pp = [a for a in calls[5] if a.startswith("PYTHONPATH=")]
print("PYTHONPATH of the Python run in a subfolder:", pp)
print("FAILURES:", failures)
sys.exit(1 if failures else 0)
