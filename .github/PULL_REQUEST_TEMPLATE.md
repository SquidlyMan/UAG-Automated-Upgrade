## What this changes

<!-- One or two sentences: the behavior before, the behavior after, and why. -->

## Checklist

- [ ] The change is in the part files under `src/parts/`, and `UAG-Automated-Deploy.ps1` was
      reassembled with `tools/Join-UagParts.ps1` (`-Check` passes). The script was not edited by hand.
- [ ] `src/parts/uad-e1-lifted.ps1` is unchanged, or the companion tool was changed first and the
      block copied again with its `# Source:` line updated (`tools/Compare-LiftedBlocks.ps1` passes).
- [ ] A test proves the change, and every test stays offline: no appliance, tenant, identity
      provider, vCenter or OVF Tool is contacted (the changed test files were run once with
      `UAG_TEST_NET_PROBE` set and the probe file stayed empty).
- [ ] `Invoke-Pester -Path ./tests` passes locally (skips by design are fine: see `CONTRIBUTING.md`).
- [ ] `tools/Test-AuthoredCode.ps1` passes (analyzer and voice); `-Help` lines are 78 characters or
      fewer.
- [ ] No password, key, token, real host name, address, tenant or account name in code, fixtures,
      output or the commit history; fixtures use `example.test` and the documentation address ranges.
- [ ] No part of Omnissa's deployment package, OVA, documentation or appliance files was added.
- [ ] `CHANGELOG.md` has a line for each user-visible change; the guide (`GETTING-STARTED.md`)
      follows any changed console text or parameter.

## Not proven yet

<!-- What this change assumes about an appliance, vCenter or OVF Tool which no lab run has shown,
     and the matching line added to docs/NOT-YET-PROVEN.md. "Nothing" is a fine answer. -->
