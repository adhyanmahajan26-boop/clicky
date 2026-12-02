"""Side-by-side table of row files from isl_rows.sh / bar_sweep.sh-style tsvs.
usage: python3 summarize_rows.py <name>=<rows tsv> [<name>=<rows tsv> ...]
For each clips row: right overall (answered / right when answered); ask rows: sent right / sent wrong / right in the
end; pick rows: the signed word among the guesses shown, of rows; oov and stream rows as they are."""
import sys

columns = [argument.split("=", 1) for argument in sys.argv[1:]]
tables = []
for name, path in columns:
    rows = {}
    for line in open(path):
        parts = line.rstrip("\n").split("\t")
        if parts[0] == "clips" and len(parts) >= 7:
            get = lambda prefix: next((p.split(" ", 1)[1] for p in parts if p.startswith(prefix + " ")), "")
            rows[f"clips {parts[1]}"] = f"{get('right')} ({get('answered')} / {get('right-when')})"
        elif parts[0] == "ask" and len(parts) >= 12:
            v = parts[3:]
            rows[f"ask {parts[1]}"] = f"right {v[2]} / wrong {v[3]} / end {v[8]}"
        elif parts[0] == "pick" and len(parts) >= 10:
            v = parts[3:]
            rows[f"pick {parts[1]}"] = f"{v[6]}% of rows"
        elif parts[0] == "oov":
            rows[f"oov {parts[1]}"] = parts[2]
        elif parts[0] == "stream":
            rows[f"stream {parts[1]}"] = " | ".join(parts[2:])
    tables.append(rows)
keys = sorted(set().union(*tables))
print("| row | " + " | ".join(name for name, _ in columns) + " |")
print("|---" * (len(columns) + 1) + "|")
for key in keys:
    print(f"| {key} | " + " | ".join(table.get(key, "-") for table in tables) + " |")
