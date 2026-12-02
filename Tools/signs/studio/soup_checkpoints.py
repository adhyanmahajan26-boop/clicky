"""Average the weights of basics (or word) runs fine-tuned from the same start ("model soup"), into a new run folder.
On new INCLUDE signers two seeds averaged read as well as averaging their probabilities, with one model to ship.
usage: soup_checkpoints.py <out run folder> <run folder> <run folder> ...   (each run's checkpoint-best.pt)"""
import copy
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from signs.training import load_checkpoint, save_checkpoint  # noqa: E402

output_folder, run_folders = Path(sys.argv[1]), [Path(folder) for folder in sys.argv[2:]]
checkpoints = [load_checkpoint(folder / "checkpoint-best.pt") for folder in run_folders]
first = checkpoints[0]
for checkpoint in checkpoints[1:]:
    if checkpoint["labels"] != first["labels"] or checkpoint.get("basics", {}).get("start_from") != first.get("basics", {}).get("start_from"):
        sys.exit("runs differ in labels or start model: their weights can't be averaged")
soup = copy.deepcopy(first)
for name, value in first["ema_state"]["model"].items():
    if value.dtype.is_floating_point:
        soup["ema_state"]["model"][name] = sum(checkpoint["ema_state"]["model"][name] for checkpoint in checkpoints) / len(checkpoints)
soup["model_state"] = soup["ema_state"]["model"]
for key in ("optimizer_state", "scheduler_state"):
    soup.pop(key, None)
soup.setdefault("basics", {})["soup_of"] = [str(folder) for folder in run_folders]
output_folder.mkdir(parents=True, exist_ok=True)
save_checkpoint(soup, output_folder / "checkpoint-best.pt")
print(f"wrote {output_folder / 'checkpoint-best.pt'} from {len(checkpoints)} runs")
