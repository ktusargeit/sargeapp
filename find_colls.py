import os
import re

collections = set()
pattern = re.compile(r"collection\(['\"]([^'\"]+)['\"]\)")

for root, dirs, files in os.walk('lib'):
    for f in files:
        if f.endswith('.dart'):
            filepath = os.path.join(root, f)
            with open(filepath, 'r', encoding='utf-8', errors='ignore') as fp:
                for line in fp:
                    for match in pattern.findall(line):
                        collections.add(match)

print("FOUND COLLECTIONS:")
for c in sorted(list(collections)):
    print(f" - {c}")
