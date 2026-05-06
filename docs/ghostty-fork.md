# Ghostty Submodule Notes

nusto pins `ghostty/` to the `manaflow-ai/ghostty` fork (same fork used by cmux).
This ensures we get cmux's terminal patches automatically.

## Updating

```bash
cd ghostty
git fetch origin
git checkout main
git merge origin/main
cd ..
git add ghostty
git commit -m "deps: bump ghostty submodule"
```

After bumping, rebuild GhosttyKit:

```bash
./scripts/setup.sh
```

## Conflicts with upstream

If patches diverge from upstream `ghostty-org/ghostty`, document conflicts here.
