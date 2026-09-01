import pathlib, sys

p = pathlib.Path(r"C:\Users\Administrator\Documents\Projects-0614\WinGet Application Manager\modules\UI\Handlers\DetailsDialog.ps1")
lines = p.read_text().splitlines()

for i in range(425, 460):
    print(f"{i+1}: {lines[i]}")
    sys.stdout.flush()
