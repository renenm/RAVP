from pathlib import Path

app = Path(defines['app'])
files = [str(app)]
symlinks = {'Applications': '/Applications'}
icon = str(app / 'Contents/Resources/RAVP.icns')
background = defines['background']
format = 'UDZO'
window_rect = ((180, 160), (620, 328))
default_view = 'icon-view'
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 108
text_size = 13
arrange_by = None
icon_locations = {'RAVP.app': (159, 164), 'Applications': (461, 164)}
