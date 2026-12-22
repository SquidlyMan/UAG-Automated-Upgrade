# Fake deployment package (tests only)

`uagdeploy.ps1` here is an offline stand-in with the same parameter block as
Omnissa's 26.09 script. It prints what it received (never a password), writes
`log-<name>.txt` and the `<name>.cfg` file the real script leaves behind on an
abnormal exit, then ends the way the real script does: the success line and
exit 0, or a bare `Exit` (exit code 0, no success line) when the VM name is
`UAGFAIL`. The end-to-end tests run the deploy script against it; nothing
contacts vCenter or OVF Tool. With `UAG_FAKE_SLEEP_SECONDS` set in the
environment the stand-in waits as many seconds before its last line, so two
children of a block overlap in a test (0.9.0). The line
`FAKE uagdeploy: noSSLVerify=True` (or `False`) says whether the stock switch
`-noSSLVerify` arrived (0.10.0).
