# 7zzUI Factory Reference

See `factory/config.json` for repo-specific gates, paths, invariants, and budgets.

## CLI Commands

- `python3 factory/scripts/factory.py status` — queue/in-progress/ready/blocked/done snapshot
- `python3 factory/scripts/factory.py validate` — validate queued work orders against `config.json`
- `python3 factory/scripts/factory.py run --dry-run` — preview scheduling waves without spawning workers
- `python3 factory/scripts/factory.py run --parallel-tickets 2 --auto-t4` — execute batch
- `python3 factory/scripts/factory.py accept <ticket-id>` — archive a merged ready ticket to `factory/done/`
- `factory/holdouts/run-holdouts.sh` — run permanent black-box holdouts
