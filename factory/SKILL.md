# 7zzUI Software Factory (`factory/`)

Self-contained batch orchestrator for `7zzUI` using `opencode-go/deepseek-v4.1-flash`.
Never modify `/Users/verneslahloh/Projects/deepseek-swarm`.

## Workflow

1. Write work orders in `factory/queue/*.json` (template: `factory/templates/work-order.example.json`).
2. Validate: `python3 factory/scripts/factory.py validate`
3. Dry-run: `python3 factory/scripts/factory.py run --dry-run`
4. Launch: `python3 factory/scripts/factory.py run --parallel-tickets 2 --auto-t4`
5. Triage packets in `factory/ready/` and `factory/blocked/` using `factory/templates/t4-verification.md`.
6. Run `factory/holdouts/run-holdouts.sh` and `SEVENZZUI_ADHOC=1 Scripts/check-full.sh` before merging into `develop` and running `python3 factory/scripts/factory.py accept <ticket-id>`.
