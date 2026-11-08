import os
import re

files = [
    r'lib\features\profile\widgets\profile_basic_info.dart',
    r'lib\features\profile\widgets\profile_teams_roles.dart',
    r'lib\features\profile\widgets\profile_edit_screen.dart',
    r'lib\features\about\screens\about_screen.dart',
    r'lib\features\about\screens\about_edit_sheet.dart',
    r'lib\features\admin\widgets\admin_team_unit_tab.dart',
    r'lib\features\cleaning\screens\cleaning_main_screen.dart',
    r'lib\features\cleaning\widgets\assignment_editor_sheet.dart',
    r'lib\features\dashboard\widgets\dashboard_summary_cards.dart',
]

for p in files:
    if not os.path.exists(p):
        print('Not found:', p)
        continue
    with open(p, 'r', encoding='utf-8') as f:
        content = f.read()
    
    if 'NetworkImage(' in content:
        if 'cached_network_image' not in content:
            content = "import 'package:cached_network_image/cached_network_image.dart';\n" + content
        content = re.sub(r'NetworkImage\(', 'CachedNetworkImageProvider(', content)
        with open(p, 'w', encoding='utf-8') as f:
            f.write(content)
        print('Replaced NetworkImage in:', p)
    else:
        print('No NetworkImage in:', p)
