# omxplorer: open your data, shape it, report on it, on your GPU. A Numbers-style data app built only from
# omxcode (mojoui) components, following the Stitch "classic" designs (docs/design/mxstudio-app/):
#   Start  → choose a file (or the sample, or a blank table)
#   Import → the columns as read, with their types and shapes, before the table exists
#   Sheet  → a toolbar for the tab you're on (the sheet's tools and formats, or the Report's tiles and filter), the formula
#            bar, the table, the inspector, the tabs along the bottom (Excel's way: tap the current one to rename it),
#            the status bar

from mojoui.view import (View, Text, Button, FilePicker, TextField, Canvas, Board, VStack, HStack, Card, Spacer, Divider,
                         Dropdown, Segmented, Toggle, Tabs, Grid, Scroll, Icon, HEADLINE, CAPTION, TITLE, PROMINENT, SUBTLE, START, CENTER, END,
                         BETWEEN, STRETCH, CARD, CARD_WARN, CARD_GOOD, TONE_ACCENT, TONE_GOOD, TONE_WARN, TONE_STRONG, NO_MSG, TOOL, TOOL_INLINE, ICON_ONLY,
                         BOARD_PLAIN, BOARD_DIM, BOARD_LIFT, BOARD_FOCUS)
from mojoui.app import App, Event
from mojoui.json import Json
from mojoui import libc
from mojoui.scene import Scene
from mojoui.canvas import Surface
from mojoui.text import Font
from mojoui.theme import Palette, Theme, hx, hex_of
from themes.liquid import liquid, liquid_palette, dark_tint
from themes.skins import skin, ledger_palette, graphite_palette, blueprint_palette
from mojoui.menus import MenuBar, Menu, Item, Separator, Submenu, ContextMenu
from mojoui.overlays import Dialog, Toast, Popover, Checkbox, Clipboard
from mojoui.view import Radio, TextArea

# omxplorer's skins (themes/: the framework knows none of them, D-260) and its brand: one green for the whole app, every
# mode (owner, 2026-11-02: "it needs greenish everywhere", D-4733, replacing D-254's indigo with a tint per mode)
comptime LEDGER = 3
comptime GRAPHITE = 4
comptime BLUEPRINT = 5
comptime LIQUID = 6  # the default (D-225)
comptime BRAND_AMBER: UInt32 = 0xFF0B9EF5  # #f59e0b Tungsten Amber (R in the low byte); Liquid dark lifts it (dark_tint)
comptime LIGHT = 0  # the appearance (Settings → Appearance, settings.txt appearance=light|dark|system): Liquid light,
comptime DARK = 1  # Liquid dark (the default, owner 2026-10-30: "we can do Liquid dark mode", D-1241), or the system's
comptime SYSTEM = 2


def skin_name(design: Int) -> String:
    """The skin's name in settings.txt and CSS classes ("ledger")."""
    return "ledger" if design == LEDGER else ("graphite" if design == GRAPHITE else ("blueprint" if design == BLUEPRINT else "liquid"))


def skin_of(name: String) -> Int:
    """A settings.txt skin name back to its skin (Liquid when unknown: the default, D-225)."""
    return LEDGER if name == "ledger" else (GRAPHITE if name == "graphite" else (BLUEPRINT if name == "blueprint" else LIQUID))


def skin_palette(design: Int, accent: UInt32 = 0, dark: Bool = False) -> Palette:
    """The skin's colours with the brand's tint over them. `dark`: Liquid dark, the tint lifted to read on its surfaces
    (the other skins have one look)."""
    var liq = liquid_palette(dark)
    var p = (ledger_palette() if design == LEDGER else (graphite_palette() if design == GRAPHITE else (blueprint_palette() if design == BLUEPRINT else liq^))).with_accent(accent)
    if design == LIQUID and accent != 0 and len(p.series) > 0:
        p.series[0] = p.accent  # (a chart's first series and a sentence's words wear Tungsten Amber)
    return p^


def skin_theme(design: Int, accent: UInt32, dark: Bool = False) -> Theme:
    var pal = skin_palette(design, accent, dark)
    return liquid(pal) if design == LIQUID else skin(skin_name(design), pal)


def appearance_of(name: String) -> Int:
    """settings.txt's appearance back to LIGHT, DARK or SYSTEM (dark when unset: omxplorer's default, D-1241)."""
    return LIGHT if name == "light" else (SYSTEM if name == "system" else DARK)
from mojoui.view import SECONDARY, ProgressBar
from mojoui.charts import grouped, fixed
from mojoui.numformat import fixed as numfixed, pow10


def money2(x: Float64) -> String:
    """x with two decimal places and thousands separators (rounded half away from zero), a minus when negative."""
    var a = x if x >= 0 else -x
    return ("-" if x < 0 else "") + numfixed(Int64(a * 100.0 + 0.5), 2, 2, True)
from mojoui.datagrid import (DataGrid, GRID_SELECTED, GRID_COLUMN, GRID_EDIT, GRID_READ_ONLY, GRID_REDRAW, GRID_FITTED, GRID_RESIZED,
                             GRID_TYPED, GRID_CLEAR, GRID_CANCEL, GRID_COMMIT)
from mojoui.sheet import Sheet, placeholder_sheet, blank_table, is_dated, INT, FLOAT, DECIMAL, TEXT, BOOL
from omxcore import Table
from mojoui.shared import away as shared_away, environment, make_dir
from mojoui.files import file_name, file_stem, file_size, file_exists, file_argument, local_path, read_recent, remember, read_setting, write_setting, adopt_config, visitor_path_ok, export_path, media_path_ok
from mojoui.csvio import read_table, shared_import, empty_import, CsvImport, CsvColumn, kind_name
from mojoui.omxfile import (
    save_omx, open_document, save_investigation, open_investigation,
    Investigation, SavedTableRef, SavedMediaRef, SavedDocRef, SavedTrackRef, SavedLink, SavedQueryItem,
    SavedCardObject, SavedCardTile, relativize_path, resolve_data_path, serialize_inline_table,
    deserialize_inline_table, INLINE_MAX_ROWS, REF_TABLE_THRESHOLD, FORMAT_INV,
)
from mojoui.numformat import (ColumnFormat, format_number, AUTO, NUMBER, CURRENCY, PERCENT, COMPACT, DATE_LONG, DATE_MONTH, DATE_ISO,
                              NUMBER_STYLES, DATE_STYLES)
from mojoui.inspector import Inspector, Section, Row, Stepper, StatCards, NavRow, InspectorPage
from mojoui.sheetchrome import Tool, FormulaBar, StatusBar, Tab, BottomTabs, AppBar
from mojoui.ribbon import Ribbon, RibbonTab, RibbonGroup, RibbonTool, ribbon_tab, ribbon_group, ribbon_tool, ribbon_picker, ribbon_toggle, RIBBON_HEAD_H, RIBBON_BAND_H, RIBBON_BAND_COMPACT_H
from mojoui.sidecar import Sidecar, SidecarState, watched_width, TRACK_LEAST, draw_sidecar_handle, DOCK_OFF, DOCK_RIGHT, DOCK_BOTTOM, SC_VIDEO, SC_SIGNALS, SC_DOCS, SC_CHARTS
from mojoui.querybook import QueryBook, SavedQuery, QB_SELECT, QB_NEW, QB_NAME, QB_SQL, QB_ASK, QB_RUN, QB_PROMOTE, QB_SNAPSHOT, QB_TO_REPORT, QB_DELETE, QB_RESIZE_SIDE, QB_RESIZE_SPLIT, QB_MESSAGES
from mojoui.cellstyle import (CellStyle, BOLD, ITALIC, UNDERLINE, STRIKE, INK_MASK, FILL_MASK, ALIGN_MASK, ink_bits, fill_bits, align_bits,
                              AUTO_ALIGN, ALIGN_LEFT, ALIGN_CENTRE, ALIGN_RIGHT, SWATCH_NAMES, swatch_name)
from mojoui.swatches import SwatchPicker, draw_swatches, swatch_at
from mojoui.tiling import Rect as TileRect
from mojoui.boardtiles import BoardTiles
from mojoui.freeboard import HOST_ZOOMS, FreeBoard, FreeCanvas, arrange_menu, ACTS, ACT_FOCUS, ACT_MOVE, ACT_FILL, ACT_TIDY, ACT_ZOOM_OUT, ACT_ZOOM_IN, ACT_ZOOM_RESET, HANDLE_MOVE, NO_SNAP, zoom_by
from mojoui.sheetpage import (SheetObject, compute, shape_of, chart_view, chart_text, object_card, readout, free_spot, object_title, groups_of, OBJ_CHART, OBJ_PIVOT,
                              CHART_BAR, CHART_LINE, HEADER_H, chart_words, chart_choices, apply_choice, chosen, chart_sentence, SLOT_NAMES, slot_text,
                              number_columns, text_columns, pivot_height, pivot_too_big, COMBINES, ORDERS, TOPS, SLOT_COMBINE, SLOT_VALUE, SLOT_GROUP, SLOT_ORDER, SLOT_TOP,
                              SLOT_FILTER, SLOT_MARK, COMBINE_COUNT, start_move, MOVE_FRAMES, NUM_ANY, NUM_OVER, NUM_UNDER, NUM_BETWEEN,
                              NUM_AT_LEAST, NUM_AT_MOST, number_words, PART_NONE)
from mojoui.sentence import Sentence
from mojoui.chartask import ask, ask_reply, typed_amount, metres_or_millions, words_of
from mojoui.reportpage import (ReportTile, ReportFilter, ReportPage, KpiTile, ChartTile, AddTile, new_tile, compute_tile, kpi_of, tile_fact, TILE_SUM, TILE_AVERAGE, TILE_COUNT,
                               TILE_CHART, TILE_DISTINCT, TILE_MEDIAN, TILE_LAST, TILE_NAMES)
from mojoui.chartview import ChartView
from mojoui.view import TAP, PAN, ZOOM, PRESS, RELEASE, HOVER
from mojoui.sample import sample_table
from mojoui.island import Island, Activity, IslandView, HIT_BODY, HIT_ACTION, IDLE as ISLAND_IDLE, RUNNING as ISLAND_RUNNING, UNDO as ISLAND_UNDO, ERROR as ISLAND_ERROR
from mojoui.tablejobs import TableWork, TableFile, Answer, ScriptAnswer
from mojoui.videoscript import VideoFunctions, VIDEO_FUNCTIONS
from mojoui.models import frame_models
from mojoui.scriptpanel import ScriptPanel, SP_RUN, SP_EXPORT, SP_OPEN, SP_CLOSED
from mojoui.script import is_script
from mojoui.recipe import Recipe, RecipeJob, read_recipe, next_recipe_folder
from mojoui.tableroom import server_tables
from mojoui.sheetjobs import warm_gpu, ChartQueue, ColumnFigures, column_job, take_numbers, Opened, open_job, OpenedDocument, DocumentJob, document_job, JobCtl, pace, stopped, Job, JOB_RUNNING, JOB_DONE, JOB_FAILED
from mojoui.clock import now_ns, shown_ms
from mojoui.addmodel import AddModel, AM_ANSWER, AM_RUN, AM_RAN, ADD_MESSAGES
from mojoui.plugins import find_plugins
from mojoui.publish import PublishPanel
from mojoui.fleetjobs import FleetOpened, FleetCamera, NotRead, EpisodeWatched, watch_job, fleet_job, camera_file, bag_argument, is_bag_path, not_read, not_read_words
from mojoui.handoff import BagColumns, BagMoment, RowsExported, moment_at, in_file, foxglove_line, rerun_line, path_line, export_job
from mojoui.applink import app_link, is_app_link, link_argument
from mojoui.hfdataset import dataset_link, hub_file, is_hub_link
from mojoui.lerobothub import clip_source
from mojoui.rangefetch import megabytes
from mojoui.lerobotfleet import is_lerobot, dataset_of, episode_formats, EPISODES_FILE
from mojoui.episodelist import EpisodeColumns, VERDICT, KEEP, DROP, listed, drops, dataset_folder, delete_command, list_job
from mojoui.clipcut import kept_clip
from mojoui.mediaspan import media_span
from mojoui.robotsearch import RobotSearch, ROBOT_MSGS
from mojoui.video import VideoSource
from mojoui.learn import LearnPanel, LP_ADD, LP_LEARN, LP_PICK, LP_ROWS, with_label_column, learn_sheet, label_rows
from mojoui.draw import rect as draw_rect, with_alpha
from mojoui.mediacard import MediaCards, CardAction, CARD_MESSAGES, CARD_LANE, OBJ_VIDEO, OBJ_IMAGE, VIDEO_TYPES, IMAGE_TYPES, is_media_file, is_video_file
from mojoui.tablecard import TableCards, picked_row, link_text, sql_name, ACTION_MIN_W, TC_GRID
from mojoui.videocard import VideoWork
from mojoui.videojobs import expect_analysis, Analyzed, Reel, analyze_job, reel_job, analyzer_names, analyzer_note, analyzer_rows, marks_of, flag_frames, segments_of, flag_columns, matching_column, lookup, codes_of
from mojoui.videojobs import analyzer_needs_log, use_analysis, INSPECTION
from mojoui.mediatimeline import MediaTimeline, value_lane
from mojoui.mediatimeline_jobs import TimelineFeed
from mojoui.trackcard import TrackCards, is_track, track_series, series_from_sheet, series_where, series_where_indexed, time_column, metric_label, metric_unit, last_off_mark, key_rows, row_words, SCAN_MOST
from mojoui.logindex import KeyIndex, KeyIndexJob
from mojoui.telemetrychart import TelemetryChart
from mojoui.mapview import MapMark, MARK_PLACE, MARK_FINDING
from mojoui.inspection_tables import is_places, read_places, compare_job, flight_plan, place_marks
from mojoui.vision_presets import DRONE_MATCH_M
from mojoui.player import PAUSE as PLAYER_PAUSE, SCRUB as PLAYER_SCRUB, VIDEO as PLAYER_VIDEO, Mark
from mojoui.view import SET_TO
from mojoui.timeseries import TimeSeries
from mojoui.videotable import VideoTable
from mojoui.videoexport import flagged_captions, Caption
from mojoui.links import Links, LINK_KEY, LINK_TIME
from mojoui.linkdrag import LinkDrag, DropCard, column_values, match_columns, is_time_column
from mojoui.timelane import TimeLane
from mojoui.peek import Peek
from mojoui.datagrid import GRID_HEADER_DRAG, GRID_HEADER_DROP, GRID_NONE, play_kind, PLAY_AUDIO
from mojoui.view import KEY
from mojoui.links import Selection, CardRows, Follow, Reaction, Link, End, BY_AGENT, BY_PERSON, LINKS_ADD, LINKS_DRAFT, LINKS_PICK, LINKS_MESSAGES, REACT_SEEK, REACT_HIGHLIGHT, REACT_SELECT, parse_link
from mojoui.starter import Starter, Question, share_starter
from mojoui.starterpanel import (StarterPanel, know_starter_tables, rail_height, STORY_PHONE_W, STORY_NONE, STORY_SHEET, STORY_TABLES, STORY_DOCS, STORY_READY,
                                 SP_TOGGLE, SP_ACT_NONE, SP_ACT_START, SP_ACT_TOGGLE, SP_ACT_STEP, SP_ACT_SKIP, SP_ACT_RESTART,
                                 SP_ACT_EXPLORE, SP_ACT_DOWNLOAD, SP_ACT_LINK, SP_ACT_SQL, SP_ACT_QUESTION, SP_ACT_LOOK, SP_RESTART)
from mojoui.systemask import SystemAsk, SystemAsks
from mojoui.effects import Every
from mojoui.asksql import AskBook, implied_sql, lineage
from mojoui.sqlname import sql_name
from mojoui.documentset import DocumentSet, SET_MESSAGES
from mojoui.documentjobs import FolderFeed, open_folder_job
from mojoui.pygil import python_reclaim
from mojoui.ocrmodel import OcrModel, TEXT_LAYER
from mojoui.documentset import READ_TEXT
from mojoui.pdfsource import Box
from mojoui.texttable import TextTable
from mojoui.pack import Pack, PackJob, Clip, Packed
from mojoui.uijobs import start_ui_job
from mojoui.utf8 import capital

# screens
comptime START_SCREEN = 0
comptime IMPORT = 1
comptime SHEET = 2
comptime ROBOT_SCREEN = 3  # Robot search (goal 71)

# messages
comptime PICK = 1  # a FilePicker returned a path (event.text)
comptime SAMPLE = 2
comptime BLANK = 3
comptime CREATE = 4  # Import → the sheet
comptime BACK = 5
comptime GRID = 6  # the table's canvas
comptime CELL_COMMIT = 7
comptime CELL_CANCEL = 8
comptime FX_COMMIT = 9  # the formula bar's Enter
comptime INSP_TAB = 10
comptime FORMAT = 11
comptime DECIMALS_LESS = 12
comptime DECIMALS_MORE = 13
comptime THOUSANDS = 14
comptime NEGATIVES = 15
comptime SYMBOL = 16
comptime ADD_ROW = 17
comptime BLOCK_CAP = 100_000  # a block's cells read one by one (its figures, Copy, a format) at most: larger blocks say so
comptime COPY = 28  # Edit > Copy (Ctrl+C): the selected cell or block, as tab-separated text
comptime NEW_FORMULA = 18
comptime FORMULA_SUBMIT = 19
comptime SORT = 20
comptime UNDO = 21
comptime TOGGLE_INSPECTOR = 22
comptime SAVE = 24
comptime IMPORT_COLUMN = 23  # Import: the column whose details show
comptime RECENT = 40  # + index (40–49): open a recent file
comptime INSERT_CHART = 25
comptime INSERT_PIVOT = 26
comptime MOVE = 27  # a sheet object dragged by its title bar
comptime CHART_STYLE = 29
comptime OBJ_VALUE = 30
comptime OBJ_GROUP = 31
comptime OBJ_ACROSS = 32
comptime OBJ_SOURCE = 63  # a pivot's Table: 0 the sheet's own, k the k-th table card
comptime REPORT_COL = 33
comptime FILTER_COL = 34
comptime FILTER_VALUE = 35
comptime ADD_TILE = 50  # + TILE_SUM … TILE_LAST (50–55)
comptime OBJ_TAP = 100  # + object: its chart's canvas
comptime OBJ_CLOSE = 200  # + object
comptime OBJ_PICK = 300  # + object: show it in the inspector
comptime TILE_TAP = 400  # + tile: a chart tile's canvas
comptime TILE_CLOSE = 500  # + tile
comptime RESIZE = 36  # a sheet object (or the table) resized by its corner
comptime SORT_ASC = 37  # the menus' sorts (the context menu's column, else the selected one)
comptime SORT_DESC = 38
comptime MENU_CLOSE = 39  # the context menu dismissed
comptime SETTINGS = 64  # File > Settings…
comptime ABOUT = 65  # Help > About omxplorer
comptime SHOW_REPORT = 66  # View > Report / Sheet
comptime SHOW_SHEET = 67
comptime FMT_NUMBER = 68  # Format as ▸ (the context menu's column, else the selected one)
comptime FMT_CURRENCY = 69
comptime FMT_PERCENT = 70
comptime UNDO_SORT = 71  # the sort toast's Undo
comptime TOAST_CLOSE = 72
comptime SETTINGS_CLOSE = 73
comptime SKIN = 74  # Settings: the skin picked (event.number)
comptime TIMINGS = 75  # Settings: show GPU timings in the status bar
comptime KEEP_INSPECTOR = 76  # Settings: the inspector opens with a sheet
comptime ABOUT_CLOSE = 77
comptime FX_HELP = 78  # the formula bar's ƒx: what formulas can do
comptime CANVAS_MODE = 7981  # Settings: tile the cards instead of the free canvas (saved as canvas=tiled, goal 78; was 94, which is TAB + 1: the Report tab's click toggled this instead)
comptime HELP_CLOSE = 79
comptime STYLE_BOLD = 80  # the format toggles: the selected cell, or the whole column when a column is selected
comptime STYLE_ITALIC = 81
comptime STYLE_UNDERLINE = 82
comptime STYLE_STRIKE = 83
comptime STYLE_ALIGN = 84  # + AUTO_ALIGN … ALIGN_RIGHT (84–87)
comptime CLEAR_FORMAT = 88
comptime PICK_INK = 89  # open the text colour's swatches (a popover), or the fill's
comptime PICK_FILL = 90
comptime PICK_CLOSE = 91
comptime SWATCH = 92  # the swatches' canvas tapped
comptime TAB = 93  # + 0 (the sheet), 1 (the Report): a bottom tab tapped
comptime RENAME_TAB = 95  # Sheet > Rename tab…: the current tab's name becomes a field
comptime RENAME_SUBMIT = 96
comptime RENAME_CANCEL = 97
comptime PREVIEW = 98  # the import preview's gestures: it scrolls (it's read-only: taps and keys do nothing)
comptime WORD_CLOSE = 99  # a chart word's choices dismissed
comptime WORD = 1000  # + ref × 10 + slot: a word of a chart's sentence tapped (ref: a sheet chart 0…39, a Report chart tile 40…79)
comptime CHOICE = 1900  # + k (k < 100): one of the tapped word's choices picked
comptime TILE_REF = 40  # (a Report tile's ref: TILE_REF + its index)
comptime ASK_CHANGE = 2000  # the ask field typed in (past CHOICE's hundred)
comptime ASK_SUBMIT = 2001  # its Return: the phrase edits the chart
comptime ASK_H = 66  # the ask field and its reply, under a chart's sentence
comptime PAGE = 2010  # + 0 (the chart's own page) … 4: the chart inspector's pages (Data, Order, Rows, Style)
comptime INSP_SET = 2020  # + slot: an inspector control changed a chart setting (event.number: the choice)
comptime NUM_PICK = 2030  # the Rows page's number condition: its kind (event.number), its low and high values (Return)
comptime NUM_LO = 2031
comptime NUM_HI = 2032
comptime NUM_KINDS: List[String] = ["Any", "Over", "Under", "At least", "At most", "Between"]
comptime SET_INK = 600  # + 0 (automatic) … 8: the Format menu's text colours
comptime SET_FILL = 610  # + 0 (none) … 8
comptime SWATCH_CANVAS = 5  # the swatches' canvas id
comptime ISLAND_CANVAS = 7  # the island's canvas id (the menu bar's living status, mojoui.island)
comptime ISLAND_TAP = 3100  # the island tapped (its action, or its panel)
comptime ISLAND_FRAME = 3101  # a display frame while the island moves or work runs: poll the jobs
comptime PANEL_CLOSE = 3102  # the island's panel closed
comptime JOBS_WAKE = 3109  # a background job or a media decoder finished (App.jobs_message: the wake pipe, no frame poll)
comptime BIG_FILE = 4 * 1024 * 1024  # from this many bytes a file opens in a background job (the island shows its progress); 4 MB: an 11 MB CSV of 63k rows took 161 ms on the UI thread (goal 47, D-4711)
comptime BIG_ROWS = 10_000_000  # from this many rows a chart's numbers and a column's figures come from background jobs
comptime SKINS: List[String] = ["Liquid", "Ledger", "Graphite", "Blueprint"]
comptime APPEARANCES: List[String] = ["Light", "Dark", "System"]
comptime APPEARANCE = 3290  # Settings: Light, Dark or System (event.number)
comptime INSERT_VIDEO = 3200  # Insert > Video… / Image…: a dialog with a file picker of that kind
comptime INSERT_IMAGE = 3201
comptime INSERT_CLOSE = 3202
comptime INSERT_TABLE = 3203  # Insert > Table…: a dialog with a table file picker (the table lands as a card beside the sheet's own)
comptime PICK_TABLE = 3204  # its picker returned a path
comptime ANALYZE_WITH = 3300  # + analyzer (ANALYZERS): the video card's Analyze popover chose one
comptime ANALYZE_CLOSE = 3310
comptime REEL_FLAG = 3320  # the Make a reel dialog: which flag keeps a frame (event.number), faces, the caption, go, close
comptime REEL_BLUR = 3321
comptime REEL_CAPTION = 3322
comptime REEL_GO = 3323
comptime REEL_CLOSE = 3324
comptime QUERY_OPEN = 3330  # the Query dialog (Insert > SQL query…, the toolbar's Query): its SQL, its answer's name, Run, close
comptime QUERY_TEXT = 3331
comptime QUERY_NAME = 3332
comptime QUERY_RUN = 3333
comptime QUERY_CLOSE = 3334
comptime SCRIPT_OPEN = 3360  # the toolbar's Script: opens the Script window (mojoui.scriptpanel over every card and video)
comptime SCRIPT_MSG = 3370  # the Script window's own messages: 3370 … 3370 + SCRIPT_MESSAGES
comptime EXPORT_CSV = 3340  # File > Export CSV: the sheet's own table as <documents>/<its name>.csv
comptime OBJ_TABLE = 5  # (Insert > Table…'s dialog: inserting = OBJ_TABLE)
comptime ACT_ANALYZE = 0  # a video card's actions (mojoui.mediacard CardAction)
comptime ACT_REEL = 1
comptime ACT_EDIT = 2
comptime ANALYZE_LOG = 3311  # the Analyze popover: which log (a track card) georeferences the video (event.number)
comptime COMPARE_OPEN = 3350  # Insert > Compare inspections…: two places tables (earlier, later), Compare, close
comptime COMPARE_A = 3351
comptime COMPARE_B = 3352
comptime COMPARE_GO = 3353
comptime COMPARE_CLOSE = 3354
comptime TRACK_MSG = 4200  # the logs in step with a video (mojoui.trackcard: 4 messages and 2 canvases a card)
comptime TRACK_CANVAS = 250
comptime MAX_TRACKS = 4
comptime TRACK_H = 330  # a new log card's height
comptime LINKS_MSG = 7600  # the sheet's links (mojoui.links: LINKS_MESSAGES), the link drag's panel (mojoui.linkdrag), the peek
comptime LINKDRAG_MSG = 7660
comptime PEEK_FRAME = 7680  # the peek's curves animating (its canvas's frames)
comptime HOLD = 7681  # a card held still on the sheet (Board(on_hold=…)): the peek
comptime DOCS_MSG = 7700  # folders of documents (mojoui.documentset): SET_MESSAGES each
comptime DOCS_CANVAS = 270
comptime MAX_DOCS = 2
comptime PICK_DOCS = 7750  # Insert > Documents…: a folder of PDFs (or one PDF) as a card
comptime PUBLIC_PACK_ROWS = 20  # the public web copy packs at most this many rows (a download, and a job on a shared server)
comptime PACK_DIR = "pack"  # Export pack writes <documents>/pack/<row's key>.pdf and .mp4
comptime ASK_TEXT = 7751  # the Query dialog's "Ask in words" (taught with the SQL beside it: mojoui.asksql.AskBook)
comptime STORY_MSG = 7800  # StarterPanel (7800–7831: Start card, Story inspector, the walkthrough)
comptime STORY_TOGGLE = STORY_MSG + SP_TOGGLE
comptime BUDGET_TICK = 7840  # the public copy's question budget: a tick while a question runs (goal 62 M7)
comptime LINKS_TOGGLE = 7682  # the toolbar's Links: the inspector shows the sheet's links
comptime LEARN_MSG = 7900  # Learn from my labels (mojoui.learn: LEARN_MESSAGES, 7900–7939)
comptime LEARN_TOGGLE = 7940  # the toolbar's Learn: the inspector shows the Learn page
comptime ADD_MODEL_MSG = 7950  # Add a model (mojoui.addmodel: ADD_MESSAGES, 7950–7961)
comptime ADD_MODEL_OPEN = 7962  # the toolbar's Add a model
comptime FLEET_PICK = 7963  # Open bags: a folder of ROS 2 bags as a fleet (mojoui.fleet, goal 68 M4)
comptime ROBOT_PICK = 7964  # Robot search: a pool (an omxcore moments index) picked (goal 71)
comptime RIBBON_TAB = 7970  # + k: the ribbon's tab k (Home, Insert, Data, Format, View, Report: goal 76)
comptime DOCK_CLOSE = 7980  # a docked panel's ✕ (or Esc on the sheet): every right-hand panel closes (goal 76)
comptime ARRANGE = 19000  # + mojoui.freeboard's ACT_… (19000–19020): the free canvas's keys (Super or Alt + arrows, F, T) and zoom (goal 78)
comptime FREE_MIN_W = 240  # the smallest a card is resized to on the free canvas
comptime FREE_MIN_H = 160
comptime RIBBON_HOME = 0
comptime RIBBON_INSERT = 1
comptime RIBBON_DATA = 2
comptime RIBBON_FORMAT = 3
comptime RIBBON_VIEW = 4
comptime RIBBON_REPORT = 5  # (contextual: only while the Report tab is open)
comptime RIBBON_QUERIES = 5  # (contextual: while Queries destination is open)
comptime DEST_DATA = 0
comptime DEST_QUERIES = 1
comptime DEST_REPORT = 2
comptime RIBBON_PIN = 8200
comptime DEST_TAB = 8201  # + 0..2: Data / Queries / Report
comptime DATA_TAB = 8210  # + 0..31: equal full-bleed data tabs (0 = primary sheet, 1+k = table card k)
comptime SIDECAR_TOGGLE = 8250
comptime SIDECAR_FLIP = 8251
comptime SIDECAR_CLOSE = 8252
comptime SIDECAR_RESIZE = 8253
comptime SIDECAR_TAB = 8255  # + 0..3: Video&Signals / Docs / Charts
comptime SIDECAR_HANDLE_CANVAS = 185
comptime QB_SIDE_CANVAS = 186
comptime QB_SPLIT_CANVAS = 187
comptime MARK_ROW = 8260
comptime NEXT_MARKED = 8261
comptime REPORT_SOURCE = 8262
comptime PREV_MARKED = 8263
comptime TOGGLE_PLAY = 8264
comptime COPY_FOXGLOVE = 8265  # a row that knows its bag, handed off (mojoui.handoff, robotics round 1): a line to paste…
comptime COPY_RERUN = 8266
comptime COPY_BAG_PATH = 8267
comptime EXPORT_ROWS = 8268  # … or the rows on screen as Parquet with a windows.json
comptime LABEL_EPISODES = 8360  # a LeRobot dataset's episodes: Label and learn, on the sheet (robotics round 2, L1)
comptime COPY_LEROBOT = 8361  # … the lerobot-edit-dataset line that leaves the dropped ones out
comptime FLEET_STOP = 8363  # a dataset on its way from the Hub: stop (what came is kept, robotics round 2, L2)
comptime LINK_TEXT = 8364  # Start: the dataset link or folder being typed (robotics round 2, Z1) …
comptime LINK_OPEN = 8365  # … its Open, or Return
comptime EXPORT_EPISODES = 8362  # … the keep / drop list as Parquet and CSV
comptime GRIPPER_CARD = "gripper"  # the picked episode's gripper line
comptime HAND_OFF = 8269  # a table title bar's Hand off: its popover opens or closes
comptime NOT_READ = 8330  # the bottom bar's "2 topics not read": the list opens or closes
comptime ROW_MENU_CLOSE = 8331
comptime QB_MSG = 8270  # + 0..47 (QueryBook: QB_MESSAGES = 48)
comptime PUBLISH_OPEN = 8340  # File > Publish to server…: saves, then asks the server (desktop only)
comptime PUBLISH_MSG = 8342  # mojoui.publish: PUBLISH_MESSAGES (8342–8349)
comptime SIDECAR_W = 390
comptime SIDECAR_BOTTOM_H = 260
comptime ROBOT_MSG = 8000  # the Robot search page (mojoui.robotsearch: ROBOT_MSGS from here)
comptime PEEK_CANVAS = 180
comptime EDITOR_MSG = 4300  # the video editor (mojoui.mediatimeline: 64 messages, 3 canvases), opened from a video card's Edit
comptime EDITOR_CANVAS = 300
comptime PLAN_ALT_M = 25.0  # the next flight plan's height over each asset
comptime TABLE_MSG = 4100  # the table cards' messages (mojoui.tablecard: 4 a card) and canvases (1 a card)
comptime TABLE_CANVAS = 230
comptime MAX_TABLES = 8
comptime MEDIA_MSG = 4000  # the video and picture cards' messages (mojoui.mediacard: 8 a card) and canvases (2 a card)
comptime MEDIA_CANVAS = 200
comptime MAX_MEDIA = 8
comptime TABLE_FRAME = 22  # the table's frame adds this much to its height (the skins' table surface pads it above and below)
comptime MEDIA_W = 720  # a new video or picture card's width (points); its height follows the media's shape
comptime TABLE_TYPES = ".csv,.tsv,.txt,.parquet,.omx"
comptime OPEN_TYPES = TABLE_TYPES + "," + VIDEO_TYPES + "," + IMAGE_TYPES
comptime MAX_OBJECTS = 40  # per sheet, and tiles per report (canvas ids 10…49, 60…99, 120…159)
comptime TABLE_H = 400  # the table's height once objects share the sheet

comptime OMX_LOGO = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="24" height="24"><g transform="translate(6 6) scale(.97)"><defs><clipPath id="L1c"><circle cx="42.0" cy="42.0" r="20.5"/></clipPath></defs><circle cx="42.0" cy="42.0" r="25.0" fill="none" stroke="#f59e0b" stroke-width="9.0"/><g clip-path="url(#L1c)"><rect x="28.5" y="47" width="7.5" height="60" rx="2" fill="#f59e0b"/><rect x="38.3" y="37.5" width="7.5" height="60" rx="2" fill="#f59e0b"/><rect x="48" y="28" width="7.5" height="60" rx="2" fill="#f59e0b"/></g><line x1="59.68" y1="59.68" x2="80" y2="80" stroke="#f59e0b" stroke-width="12" stroke-linecap="round"/></g></svg>'  # logo 1, Tungsten Amber lens over bars
comptime LINKS = "omxplorer"  # the scheme web pages open it by (omxplorer://open?hf=…, mojoui.applink; linux/install.sh.in registers it)
comptime APP = "omxcode"  # (settings live in ~/.config/omxcode; ~/.config/omxapp's are adopted, D-285)
comptime W = 1440  # the window (Stitch's artboards; the web check's viewport)
comptime INSPECTOR_W = 300
comptime SHELL_CHROME_H = 147  # the formula bar, the board's padding, the bottom tabs and the status bar, with their gaps (goal 76: measured, the Board's scroller 632 high at 1440x900 under a 121-pt ribbon; the ribbon's own height is ribbon_h())
comptime RIBBON_PAD_H = 5  # what a theme adds to a ribbon band (Liquid: 2 + 2 padding and its edge line; goal 76: measured)
comptime BOARD_PAD = 12  # the board's padding inside the docked chrome (shell A, goal 54)
comptime TILE_MIN_W = 300  # the smallest a tiled card is made while the Board has room (goal 54)
comptime TILE_MIN_H = 200
comptime CHROME_H = 252  # the menu bar, toolbar, formula bar, bottom tabs, status bar and the gaps between them (goal 25: measured)
comptime COMPACT_W = 1100  # narrower windows: the ribbon's tools show only their icons (their titles are tooltips): its widest tab, Home, needs ~1,050 pt labelled (goal 76)
comptime FX_H = 42  # the formula bar and its gap (the report has none: its page is that much taller)
comptime SYMBOLS: List[String] = ["$", "€", "£", "₹"]
comptime NEGATIVE_STYLES: List[String] = ["−1,234", "(1,234)"]


struct Main(App):
    var screen: Int
    var has_table: Bool
    var frame: Sheet
    var ran_gpu: Bool  # the last totals ran on the GPU
    var imp: CsvImport
    var source: String  # what the table came from (a path, "sample", "blank")
    var data_source: String  # original CSV/Parquet path (kept across .omx Save so near_file keeps finding sibling media)
    var doc_path: String  # saved/opened .omx document path ("": unsaved)
    var ref_only_source: String  # preserved source_ref when opened from a ref_only .omx (so Save doesn't wipe it if data was missing)
    var restore_tables: List[SavedTableRef]  # format-3 restore queue: external table files to open one at a time
    var restore_table_active: Optional[SavedTableRef]
    var restore_docs: List[SavedDocRef]  # format-3 restore queue: document folders to open one at a time
    var restore_doc_active: Optional[SavedDocRef]
    var restore_tracks: List[SavedTrackRef]  # applied once tables & media land
    var restore_links: List[SavedLink]  # applied once queued cards land
    var restore_card_objects: List[SavedCardObject]
    var restore_card_tiles: List[SavedCardTile]
    var restore_seeks: List[Tuple[Int, Float64]]  # (media card index, playhead seconds) applied once probe lands
    var restore_sidecar_dock: Int  # -1 = none pending; else 0..2 applied after restore finishes
    var restore_sidecar_tab: Int
    var restore_data_dir: String
    var restore_missing: List[String]  # missing referenced files recorded during open
    var link_text: String  # Start's "Open a dataset link or folder", as typed
    var episode_asked: Int  # the episode the link being opened names (-1: none)
    var followed_row: Int  # the sheet's row last followed through the links (-1 none)
    var followed_links: Int  # links.changed when it was followed (a link made or removed: the row is followed again)
    var log_index: Optional[KeyIndex]  # a long log's key index (mojoui.logindex), built in a job the first time it's sliced
    var log_index_table: String  # the log it indexes
    var log_index_job: Optional[Job[KeyIndex]]
    var pending_slice: Optional[Follow]  # the slice asked for while its log's index was being built
    var huge_lane: String  # the time-linked log too long to paint whole, last said (said once, not on every Links keystroke)
    var name: String  # the table's name (the file's name without .csv)
    var grid: DataGrid
    var preview: DataGrid  # Import: the first rows, read-only
    var font: Font
    var pal: Palette
    var win_w: Int  # the window's content area in points (App.resize; W × 900 until the host says)
    var win_h: Int
    var view_w: Int  # the window's width as the host says (win_w is at least 640 for the sheet; a phone page needs the real one)
    var robot: RobotSearch  # Robot search by example (goal 71): its page
    var looks: List[Theme]  # the skin's themes, one per tint (make_looks)
    var skin: Int  # the design (LIQUID by default, D-225, D-1241; Settings → Appearance writes settings.txt, D-156)
    var appearance_mode: Int  # LIGHT, DARK (the default) or SYSTEM: Liquid's light or dark (D-1241)
    var system_dark: Bool  # what the system said last (App.appearance)
    var import_col: Int
    var insp_tab: Int  # 0 Table, 1 Cell
    var inspector_open: Bool
    var keep_panels: Bool  # Settings' "Open the inspector with a sheet" (saved as panels=open), not whether one is open now
    var formula_open: Bool  # the formula bar adds a column instead of editing a cell
    var edit_text: String
    var message: String
    var block_lines: List[String]  # the block's figures for the status bar (computed when the selection changes, not per redraw)
    var stats: List[Tuple[String, String]]  # the selected column's figures for the inspector's cards, and what they're for
    var stats_key: String
    var clip_text: String  # what Copy put on the clipboard last, and its version (the Clipboard view)
    var clip_version: Int
    var sum: Int  # the selected column's total and count (GPU, with the session's edits)
    var count: Int
    var no_sum: Bool  # its numbers pass 64 bits when added up: a dash, not a 0
    var milliseconds: Float64
    var recent: List[String]
    var version: Int
    var objects: List[SheetObject]  # charts and pivots on the sheet
    var media: MediaCards  # videos and pictures on the sheet (Board children after the objects)
    var tables: TableCards  # tables besides the sheet's own: a file added (Insert > Table…), a query's answer (Board children after the media)
    var tracks: TrackCards  # logs in step with a video: a chart with its cursor and a map (Board children after the tables)
    var editor: Optional[MediaTimeline]  # a video card's Edit: the editor over the whole window, until Done
    var feed: TimelineFeed
    var comparing: Optional[Job[Sheet]]  # Insert > Compare inspections, running (mojoui.inspection_tables.compare_job)
    var comparing_names: Tuple[String, String]
    var comparing_t0: Int
    var work: TableWork  # Insert > Table, the queries, Export CSV: jobs (mojoui.tablejobs), taken on JOBS_WAKE
    var warming: Optional[Job[Int]]  # the GPU started off the UI thread at launch (sheetjobs.warm_gpu): kept until it ends
    var compare_open: Bool  # Insert > Compare inspections…: its choices (indices into place_tables())
    var compare_a: Int
    var compare_b: Int
    var table_title: String  # the sheet's own table's title when it isn't the tab's name ("warehouse.mp4 · detections"), else ""
    var video: VideoWork  # the video cards' Analyze / Make a reel / Edit work (mojoui.videocard): its jobs and the last analysis' rows
    var found_table: String  # where the analysis' rows are shown: "" the sheet's own table, else a card's name
    var analyze_card: Int  # the card whose Analyze popover is open, -1 none
    var reel_card: Int  # the card whose Make a reel dialog is open, -1 none
    var reel_flag: Int  # the dialog's choices: which flag column (an index into reel_flags()), blur faces, which caption (0: none)
    var reel_blur: Bool
    var reel_caption: Int
    var reel_captions: List[Tuple[String, Int, Int, Int]]  # caption choices: (label, table card (-1: the sheet's own), key column, value column)
    var query_open: Bool
    var query_text: String
    var query_name: String
    var query_said: String
    var script: ScriptPanel  # the Script window (its text, section, last run)
    var recipe_job: Optional[Job[Recipe]]  # Export recipe, running
    var script_marked: String  # the video whose player shows a script's boxes ("": none)
    var inserting: Int  # Insert > Video… or Image… open: OBJ_VIDEO or OBJ_IMAGE (0: closed)
    var active: Int  # the object the inspector shows (-1: none)
    var source_card: String  # the table card whose cells or header were last picked ("": the sheet's own table was): a new pivot reads it
    var chart_sizes: List[Tuple[Float64, Float64]]  # per canvas id: points from the last draw (taps)
    var sheet_tab: Int  # 0: the table's sheet, 1: the Report
    var tiles: List[ReportTile]
    var filter: ReportFilter
    var report_col: Int  # the column new tiles use
    var seen_edits: Int  # the frame's edit count when the objects and tiles were last computed
    var table_x: Int  # the table's place and size on the sheet (it moves and resizes like any object)
    var table_y: Int
    var table_w: Int
    var table_h_set: Int  # 0: automatic
    var board_tiles: BoardTiles  # the Board's cards as tiles (mojoui.boardtiles, goal 54): every card's place comes from it
    var free: Bool  # the sheet's cards on a free canvas (goal 78: each keeps its own place and size); False: they tile as before (Settings, an old .omx)
    var fb: FreeBoard  # the free canvas's drag, zoom, focus and guides (mojoui.freeboard)
    var table_touched: Bool  # (free canvas) the table was moved or resized: it no longer follows the window while it's the only card
    var reveal: Int  # the sheet child to scroll into view (a new object), and how many times asked
    var reveal_count: Int
    var ctx_col: Int  # the column a context menu is open for (-1: none), and where it opened on the grid
    var ctx_x: Int
    var ctx_y: Int
    var settings_open: Bool  # File > Settings…
    var about_open: Bool  # Help > About
    var help_open: Bool  # ƒx's popover
    var toast: String  # the toast showing ("" none) and what its Undo does
    var toast_undo: Int
    var show_timings: Bool  # Settings: the GPU time in the status bar (settings.txt: timings)
    var sheet_name: String  # the sheet tab's name (the document's name until it's renamed; the file keeps the document's)
    var report_name: String  # the Report tab's name ("Report" until it's renamed)
    var renaming: Int  # the tab being renamed (0 the sheet, 1 the Report), -1 none
    var picking: Int  # the swatches open: PICK_INK or PICK_FILL, 0 none
    var word_ref: Int  # a chart word whose choices are open: its chart (a ref) and slot; -1 none
    var asking: Int  # the chart whose ask field shows (the last one tapped, inserted or asked): a ref, -1 none
    var ask_text: String  # what's typed in it
    var ask_said: String  # what it said back last
    var lit: List[Int]  # the slots the last ask changed (marked once), on chart `asking`
    var chart_undo: List[Tuple[Int, Int, SheetObject]]  # chart changes Undo can take back: (the table's undo depth then, the chart's ref, the chart before)
    var insp_page: Int  # the chart inspector's page (0: the chart; 1 Data, 2 Order, 3 Rows, 4 Style)
    var word_slot: Int
    var island: Island  # the menu bar's living status (D-255): the document at rest, work running, results, undo, errors
    var island_v: Int  # its canvas's version (a new picture each frame it moves)
    var island_undo: Int  # what its Undo does (NO_MSG: none)
    var panel_open: Bool  # its panel: the document, Recent, Device
    var ops: List[Tuple[String, String, Int]]  # Recent: what was done, its time ("0.69 s on …", or ""), its Undo message (NO_MSG: none), newest last
    var timings: List[Float64]  # the last queries' milliseconds (Device: the last 12, p50, p95)
    var charts: ChartQueue  # charts waiting for their numbers (big tables: background jobs)
    var held: List[Tuple[Int, SheetObject]]  # what a waiting chart showed before its change: drawn (faded) until its numbers land
    var col_job: Optional[Job[ColumnFigures]]  # the selected column's figures, coming (big tables)
    var col_started: Int
    var col_orphans: List[Job[ColumnFigures]]  # column jobs cancelled for a newer column, their threads not yet stopped
    var opening: Optional[Job[Opened]]  # a big file being read (its path in `source` once it lands)
    var opening_doc: Optional[Job[OpenedDocument]]  # … or a document (a server's: elsewhere it's read at once)
    var opening_path: String
    var trace: Bool  # MOJOUI_TRACE: the jobs say what they do (for scripts/check)
    var links: Links  # the sheet's links: made by a person (a column dragged onto a card) or an agent, never by the app
    var ld: LinkDrag  # a column being dragged onto a card, and the panel that confirms the link
    var peek: Peek  # a card held: what it's linked to
    var links_open: Bool  # the inspector shows the Links panel
    var learn: LearnPanel  # Learn from my labels (goal 68): its page in the inspector
    var addm: AddModel  # Add a model (goal 68): its dialog, downloads and answers
    var addm_col: Int  # the text column a text model ran on (its row: addm_row)
    var addm_row: Int
    var addm_col_name: String  # … and its column's name and the sheet's: a run that lands on another sheet is refused
    var addm_sheet: String
    var fleet_job: Optional[Job[FleetOpened]]  # Open bags: the folder being read (mojoui.fleetjobs)
    var fleet_path: String
    var fleet_cams: List[FleetCamera]  # the fleet's cameras as videos; the story's hero run's open as cards once it's ready
    var fleet_hero: String
    var fleet_problems: List[String]  # bags and files it couldn't read, in the reader's words
    var fleet_fetched: String  # … what came for the one open
    var fleet_share: Int  # … percent of it
    var fleet_far: String  # … it comes from the Hub: how far it is, in words ("": it lies here)
    var fleet_data: String  # … a LeRobot dataset's folder ("": bags)
    var fleet_unread: List[NotRead]  # … its features that aren't in the table
    var fleet_t0: Int  # when it was asked for (the trace says how long until its first rows)
    var watching: Optional[Job[EpisodeWatched]]  # the picked episode: its clip being cut, its gripper being read
    var watch_card: String  # the video card it plays in
    var copy_line: Bool  # Copy command on a list too long for a line: the export writes the file it names, then it's copied
    var unread: List[NotRead]  # topics of the open fleet nothing decoded, and why (the runs' `skipped`)
    var unread_open: Bool
    var hand_open: Bool  # the Hand off popover
    var row_menu: String  # the table card's grid a right click opened the row menu over ("": none), and where
    var row_menu_x: Int
    var row_menu_y: Int
    var rows_job: Optional[Job[RowsExported]]  # Export rows, running
    var pub: PublishPanel  # Publish to server… (mojoui.publish)
    var starter: Starter  # the starter the Start screen offers (OMX_STARTER; none: no folder)
    var story: StarterPanel  # mojoui.starterpanel: Start card, Story inspector, and the walkthrough
    var story_run: String  # the run the story's per-run question last answered for (its log card)
    var story_time: Float64  # the video's time the walkthrough's log last followed
    var story_run_next: String  # one picked since, asked once no query runs ("": none)
    var tour_seek_pending: Float64  # >= 0: tour step waiting to seek+pause once video probe lands
    var sys: SystemAsks  # platform asks (e.g. open_url for Download GPU app)
    var ribbon_at: Int  # the ribbon's selected tab (RIBBON_HOME…; remembered for the session, not saved in the document)
    var docs_dir: String  # where documents go ("": OMX_DOCUMENTS or ~/Documents/omxplorer); the web host's per-visitor folder (App.hosted)
    var public: Bool  # on the public internet (App.hosted): files the person keeps are handed over as downloads
    var handover: String  # a file or folder made for the person to keep, until the host takes it (App.take_download)
    var has_allowed_paths: Bool  # per-session path allowlist active (e.g. a share link visitor)
    var allowed_paths: List[String]  # canonical paths (or trailing-'/' folders) this shared session may open
    var docs: List[DocumentSet]  # folders of documents on the sheet (Board children after the logs)
    var doc_feeds: List[FolderFeed]  # their page pictures and reads (jobs), one per set
    var query_ask: String  # the Query dialog's question in words
    var asked_sql: String  # the SQL the last query ran (JOIN LINKED written out): its answer's lineage
    var book: AskBook  # questions taught with their SQL
    var packing: Optional[Job[Packed]]  # Export pack: a table's rows as PDFs and clips (mojoui.pack)
    var pack_card: String  # the table it packs
    var doc_opening: Optional[Job[DocumentSet]]  # Insert > Documents…: the folder being opened (mojoui.documentjobs)
    var doc_opening_path: String
    var dest: Int  # DEST_DATA, DEST_QUERIES, DEST_REPORT
    var active_table: Int  # 0: primary self.frame, 1+k: self.tables.cards[k]
    var ribbon_pinned: Bool  # whether the ribbon band stays expanded (settings.txt: ribbon=pinned|unpinned)
    var sidecar: SidecarState  # unified docked sidecar (Right / Bottom / Off) for video, signals, docs, charts
    var qb: QueryBook  # dedicated Queries workspace (left index + schema, large SQL editor + inline results)
    var marked: List[Int]  # Spotfire-style marked rows on the primary table (sorted indices)
    var report_source: Int  # 0: primary sheet, 1+k: self.tables.cards[k] for new Report tiles

    def __init__(out self):
        self.screen = START_SCREEN
        self.has_table = False
        self.frame = placeholder_sheet()
        self.ran_gpu = False
        self.imp = empty_import()
        self.source = ""
        self.data_source = ""
        self.doc_path = ""
        self.ref_only_source = ""
        self.restore_tables = List[SavedTableRef]()
        self.restore_table_active = None
        self.restore_docs = List[SavedDocRef]()
        self.restore_doc_active = None
        self.restore_tracks = List[SavedTrackRef]()
        self.restore_links = List[SavedLink]()
        self.restore_card_objects = List[SavedCardObject]()
        self.restore_card_tiles = List[SavedCardTile]()
        self.restore_seeks = List[Tuple[Int, Float64]]()
        self.restore_sidecar_dock = -1
        self.restore_sidecar_tab = 0
        self.restore_data_dir = ""
        self.restore_missing = List[String]()
        self.followed_row = -1
        self.followed_links = 0
        self.log_index = None
        self.log_index_table = ""
        self.log_index_job = None
        self.pending_slice = None
        self.huge_lane = ""
        self.name = ""
        self.grid = DataGrid()
        self.preview = DataGrid()
        self.font = Font()
        self.looks = List[Theme]()
        adopt_config(APP, "omxapp")
        # Single unified Liquid theme, Dark by default
        self.skin = LIQUID
        self.appearance_mode = appearance_of(read_setting(APP, "appearance", "dark"))
        self.system_dark = False
        self.win_w = W
        self.view_w = W
        self.robot = RobotSearch(ROBOT_MSG)
        self.win_h = 900
        self.pal = skin_palette(self.skin, 0, self.appearance_mode == DARK)
        self.import_col = 0
        self.insp_tab = 1
        self.keep_panels = read_setting(APP, "panels", "closed") == "open"
        self.inspector_open = self.keep_panels  # (goal 76: the right-hand panels start closed; the old "inspector" setting is not read, so its "yes" is ignored; a person's later choice is kept under "panels", D-7610)
        self.formula_open = False
        self.edit_text = ""
        self.message = ""
        self.sum = 0
        self.count = 0
        self.no_sum = False
        self.clip_text = ""
        self.stats = List[Tuple[String, String]]()
        self.stats_key = ""
        self.block_lines = List[String]()
        self.clip_version = 0
        self.milliseconds = 0
        self.recent = read_recent(APP)
        self.objects = List[SheetObject]()
        self.media = MediaCards(MEDIA_MSG, MEDIA_CANVAS, MAX_MEDIA)
        self.tables = TableCards(TABLE_MSG, TABLE_CANVAS, MAX_TABLES)
        self.tracks = TrackCards(TRACK_MSG, TRACK_CANVAS, MAX_TRACKS)
        self.editor = None
        self.feed = TimelineFeed()
        self.work = TableWork()
        self.comparing = None
        self.comparing_names = (String(""), String(""))
        self.comparing_t0 = 0
        self.warming = warm_gpu()  # (the driver's ~0.2 s start-up on a job's thread: the first sheet made on the UI thread doesn't pay it)
        self.compare_open = False
        self.compare_a = 0
        self.compare_b = 1
        self.table_title = ""
        self.video = VideoWork()
        self.found_table = ""
        self.analyze_card = -1
        self.reel_card = -1
        self.reel_flag = 0
        self.reel_blur = True
        self.reel_caption = 0
        self.reel_captions = List[Tuple[String, Int, Int, Int]]()
        self.query_open = False
        self.query_text = ""
        self.query_name = "Query 1"
        self.query_said = ""
        self.script = ScriptPanel(SCRIPT_MSG)
        self.recipe_job = None
        self.script_marked = ""
        self.inserting = 0
        self.active = -1
        self.source_card = ""
        self.chart_sizes = List[Tuple[Float64, Float64]](length=1000, fill=(400.0, 240.0))
        self.sheet_tab = 0
        self.tiles = List[ReportTile]()
        self.filter = ReportFilter(-1, 0)
        self.report_col = -1
        self.seen_edits = 0
        self.table_x = 0
        self.table_y = 0
        self.table_w = 0
        self.table_h_set = 0
        self.board_tiles = BoardTiles(TILE_MIN_W, TILE_MIN_H)
        self.free = read_setting(APP, "canvas", "free") != "tiled"
        if environment("OMX_CANVAS") != "":  # (a run's own choice over the setting: OMX_CANVAS=tiled for the older checks that measure the tiling, goal 78)
            self.free = environment("OMX_CANVAS") != "tiled"
        self.fb = FreeBoard(FREE_MIN_W, FREE_MIN_H)
        self.table_touched = False
        self.reveal = -1
        self.reveal_count = 0
        self.ctx_col = -1
        self.ctx_x = 0
        self.ctx_y = 0
        self.settings_open = False
        self.about_open = False
        self.help_open = False
        self.toast = ""
        self.toast_undo = NO_MSG
        self.show_timings = read_setting(APP, "timings", "yes") != "no"
        self.sheet_name = ""
        self.report_name = "Report"
        self.renaming = -1
        self.picking = 0
        self.word_ref = -1
        self.word_slot = 0
        self.asking = -1
        self.ask_text = ""
        self.ask_said = ""
        self.marked = List[Int]()
        self.active_table = 0
        self.report_source = 0
        self.qb = QueryBook()
        self.dest = DEST_DATA
        self.lit = List[Int]()
        self.insp_page = 0
        self.chart_undo = List[Tuple[Int, Int, SheetObject]]()
        self.island = Island()
        self.island_v = 0
        self.island_undo = NO_MSG
        self.panel_open = False
        self.ops = List[Tuple[String, String, Int]]()
        self.timings = List[Float64]()
        self.charts = ChartQueue()
        self.held = List[Tuple[Int, SheetObject]]()
        self.col_job = None
        self.col_started = 0
        self.col_orphans = List[Job[ColumnFigures]]()
        self.opening = None
        self.opening_doc = None
        self.opening_path = ""
        self.trace = environment("MOJOUI_TRACE") != ""
        self.links = Links(LINKS_MSG)
        self.ld = LinkDrag(LINKDRAG_MSG)
        self.peek = Peek(PEEK_CANVAS, PEEK_FRAME)
        self.links_open = False
        self.learn = LearnPanel(LEARN_MSG)
        self.addm = AddModel(ADD_MODEL_MSG, self.trace)
        self.addm_col = -1
        self.addm_row = 0
        self.addm_col_name = ""
        self.addm_sheet = ""
        self.fleet_job = None
        self.fleet_path = ""
        self.fleet_cams = List[FleetCamera]()
        self.fleet_hero = ""
        self.fleet_problems = List[String]()
        self.fleet_far = ""
        self.fleet_share = 0
        self.fleet_fetched = ""
        self.fleet_data = ""
        self.fleet_unread = List[NotRead]()
        self.fleet_t0 = 0
        self.watching = None
        self.watch_card = ""
        self.copy_line = False
        self.unread = List[NotRead]()
        self.unread_open = False
        self.hand_open = False
        self.row_menu = ""
        self.row_menu_x = 0
        self.row_menu_y = 0
        self.rows_job = None
        self.pub = PublishPanel(PUBLISH_MSG)
        self.starter = Starter()
        if environment("OMX_STARTER") != "":
            try:
                self.starter = Starter.read(environment("OMX_STARTER"))
            except e:
                print("STARTER: " + String(e), flush=True)
        if environment("OMX_ROBOT_POOL") != "":  # (open straight into Robot search: the demo, its checks and its film, goal 71)
            self.robot.open(environment("OMX_ROBOT_POOL"))
            self.screen = ROBOT_SCREEN
        self.story = StarterPanel(STORY_MSG)
        self.story_run = ""
        self.story_run_next = ""
        self.story_time = -1.0
        self.tour_seek_pending = -1.0
        self.sys = SystemAsks()
        self.ribbon_at = RIBBON_HOME
        self.docs_dir = ""
        self.public = False
        self.handover = ""
        self.has_allowed_paths = False
        self.allowed_paths = List[String]()
        self.docs = List[DocumentSet]()
        self.doc_feeds = List[FolderFeed]()
        self.query_ask = ""
        self.asked_sql = ""
        self.book = AskBook()
        self.packing = None
        self.pack_card = ""
        self.doc_opening = None
        self.doc_opening_path = ""
        self.dest = DEST_DATA
        self.active_table = 0
        self.ribbon_pinned = read_setting(APP, "ribbon", "unpinned") == "pinned"
        self.sidecar = SidecarState()
        self.qb = QueryBook()
        self.marked = List[Int]()
        self.report_source = 0
        self.version = 1
        self.link_text = ""
        self.episode_asked = -1
        var auto_open = environment("OMX_OPEN")  # a file to open straight away: OMX_OPEN (scripts/omxplorer.sh), or
        if auto_open == "":  # (an "Open in omxplorer" link, from a web page: the desktop hands it over as a word)
            auto_open = link_argument(LINKS)
        if auto_open == "":  # the command line's (`omxplorer path/to/file.csv`, the launcher entry's %u)
            auto_open = file_argument([".csv", ".parquet", ".omx"])
        if auto_open == "":  # (or bags: `omxplorer /data/bags`, a rosbag2 folder, an .mcap or a .db3)
            auto_open = bag_argument()
        self.make_looks()
        if auto_open != "":
            self.open_path(auto_open)
        elif self.starter.has_tour() and environment("OMX_NO_AUTO_TOUR") == "":
            self.start_story()

    @staticmethod
    def init_shared():
        """The starter's tables, read once for every session of the process (mojoui.starter, goal 62): a visitor's
        story reads them where they are. Nothing without OMX_STARTER."""
        _ = share_starter(environment("OMX_STARTER"))

    def title(self) -> String:
        return "omxplorer" + (" · " + self.name if self.name != "" else "")

    def window_size(self) -> Tuple[Int, Int]:
        return (W, 900)

    def dark(self) -> Bool:
        """Liquid dark now: the appearance picked, or the system's."""
        return self.appearance_mode == DARK or (self.appearance_mode == SYSTEM and self.system_dark)

    def appearance(mut self, dark: Bool):
        """The system's light or dark: followed when the appearance is System."""
        var was = self.dark()
        self.system_dark = dark
        if self.dark() != was:
            self.restyle()

    def restyle(mut self):
        """The looks and the canvases' palette again (a skin or an appearance picked, the system switched)."""
        self.pal = skin_palette(self.skin, self.accent(), self.dark())
        self.make_looks()
        self.grid.redraw()
        self.preview.redraw()
        self.version += 1

    def resize(mut self, width: Int, height: Int):
        """The window's content area: the sheet, the report and the inspector fill it (goal 25 M2)."""
        self.win_w = max(width, 640)
        self.view_w = width
        self.story.fit(self.starter, 1 if width < 1100 else 8)  # (the questions panel and the Walkthrough button it points at need the room)
        if self.screen == ROBOT_SCREEN:
            self.robot.fit(self.robot_w())
        self.win_h = max(height, 480)
        self.sidecar.clamp_size(self.win_w, self.win_h)
        self.look_panel()
        self.retile()
        if self.editor:
            self.editor.value().resize(self.win_w - 40, self.win_h - 32)  # (less the editor's margins)

    def tour_focused(self) -> Bool:
        """True while the walkthrough is active: hides spreadsheet formatting chrome so the story & cards lead."""
        return self.story.tour_active and self.starter.has_tour()

    def tour_phone(self) -> Bool:
        """True on a narrow/phone viewport (< 760 pt) while the walkthrough is active."""
        return self.tour_focused() and self.view_w < STORY_PHONE_W

    def grid_h(self) -> Int:
        """The sheet's height: the window less the active top/bottom chrome and story rail when active."""
        var rh = rail_height(self.view_w) if self.story.tour_active else 0
        var floor_h = 200 if self.story.tour_active else 240
        if self.tour_phone():
            return max(floor_h, self.win_h - rh - 2 * BOARD_PAD)
        if self.tour_focused():
            return max(floor_h, self.win_h - rh - 2 * BOARD_PAD - 30)
        var bottom_dock = self.sidecar.height + 1 if self.sidecar_bottom_active() else 0
        return max(floor_h, self.win_h - SHELL_CHROME_H - self.ribbon_h() - rh - bottom_dock)

    def asks(mut self) -> List[SystemAsk]:
        return self.sys.take()

    def theme(self) -> Theme:
        """The skin in the brand's tint (kept: made when the skin or the appearance changes)."""
        if len(self.looks) > 0:
            return self.looks[0].copy()
        return skin_theme(self.skin, self.accent(), self.dark())  # (before make_looks has run)

    def make_looks(mut self):
        """The skin's theme (Liquid: the brand's green; others: their own)."""
        self.looks = List[Theme]()
        self.looks.append(skin_theme(self.skin, self.accent(), self.dark()))

    def accent(self) -> UInt32:
        """Liquid's tint: Tungsten Amber across every mode; other skins keep theirs."""
        return BRAND_AMBER if self.skin == LIQUID else 0

    def logo(self) -> String:
        return OMX_LOGO  # omxplorer's own skin on every platform (D-149), never the desktop's theme

    # ---------- data in ----------

    def use_table(mut self, var sheet: Sheet):
        """The new table takes over; only then is the old one's memory given back (CPU and GPU: ~26 GB at 100M
        rows). A file that fails to open never gets here, so the sheet on screen stays intact."""
        self.drop_jobs()  # (they read the old table and its GPU copy: stopped before those are given back)
        self.followed_row = -1  # (a new sheet: its rows are followed afresh)
        swap(self.frame, sheet)  # (sheet is the old one now)
        sheet.release()
        self.has_table = True
        self.stats_key = ""  # (the new file's edits count from 0 again: its stats are its own)
        self.chart_undo = List[Tuple[Int, Int, SheetObject]]()  # (chart edits name the old table's columns and charts)
        self.asking = -1
        self.word_ref = -1
        self.lit = List[Int]()
        self.insp_page = 0
        self.ask_text = ""
        self.ask_said = ""
        self.unread = List[NotRead]()  # (a fleet's own: said again when one is ready)
        self.unread_open = False
        self.hand_open = False
        self.row_menu = ""
        self.marked = List[Int]()
        self.active_table = 0
        self.report_source = 0
        self.qb = QueryBook()
        self.dest = DEST_DATA

    def open_path(mut self, path: String):
        """A CSV or Parquet file → the Import step (its columns as read; a Parquet file too big for memory is streamed,
        D-184); an .omx document → straight to its sheet; a video or picture → a card on the sheet (a new one when none is
        open). A bare file name is looked up in the documents folder (OMX_DOCUMENTS), where Save puts documents."""
        if is_app_link(path, LINKS):  # (a web page's words, so before any file is looked for: a dataset's name and nothing else, mojoui.applink)
            self.open_app_link(path)
            return
        if is_hub_link(path):  # (a dataset on the Hugging Face Hub, by its link: no file of this machine)
            self.open_fleet(path)
            self.version += 1
            return
        if not path.startswith("/") and path.find("/").or_else(-1) < 0 and not file_exists(path):
            var docs = self.documents() + "/" + path
            if file_exists(docs):
                self.open_path(docs)
                return
        if not self.path_allowed(path):
            self.message = "That file isn't part of this shared investigation"
            self.version += 1
            return
        if "\uFFFD" in path and libc.realpath(path) == "":  # (Linux takes any bytes as a name; one that isn't UTF-8 is shown, and can't be opened)
            self.message = "The name of " + file_name(path) + " isn't UTF-8 text: rename it, then open it again"
            self.version += 1
            return
        if is_media_file(path):
            self.open_media(path)
            return
        if is_bag_path(path):  # (robotics round 1, R3: a folder of bags, or one bag, is a fleet)
            self.open_fleet(path)
            self.version += 1
            return
        if path.lower().endswith(".omx"):
            var body = DocumentJob(path, environment("OMX_DATA_DIR"), not self.public and not self.has_allowed_paths, self.has_allowed_paths, self.allowed_paths)
            if server_tables():  # (measured first, which takes a moment: in a job, so everybody else's pages go on)
                self.stop_opening()
                self.opening_doc = document_job(body^)
                self.opening_path = path
                self.say(Activity.running("Opening " + file_name(path), 0.0, ""))
                self.version += 1
                return
            try:
                var doc = body.run(JobCtl())
                self.document_landed(path, doc)
            except e:
                self.message = String(e)
            self.version += 1
            return
        var for_story = self.story.phase == STORY_SHEET and path == self.starter.path(self.starter.sheet)
        if not for_story:
            self.story.close()
            self.tour_seek_pending = -1.0
        var sh = shared_import(path)
        if sh:
            try:
                var imp = sh.take()
                var sheet = Sheet(imp.scan.value()) if imp.streamed() else Sheet(imp.table)
                imp.let_go()
                var shapes = List[List[Float64]]()
                if not for_story and not sheet.streamed():
                    for c in range(sheet.stored()):
                        try:
                            shapes.append(shape_of(sheet, c))
                        except:
                            shapes.append(List[Float64]())
                self.imported(path, imp^, sheet^, shapes^)
            except e:
                self.message = String(e)
            self.version += 1
            return
        var bytes = 0
        try:
            bytes = file_size(path)
        except:
            pass
        if bytes >= BIG_FILE or server_tables():  # (read in a job: the window stays live, the island shows how far it is)
            self.stop_opening()  # (a file still being read gives way to this one)
            self.opening = open_job(path)
            self.opening_path = path
            if self.trace:
                print("JOB: start open " + file_name(path))
            self.say(Activity.running("Opening " + file_name(path), 0.0, grouped(bytes // (1024 * 1024)) + " MB"))
            self.version += 1
            return
        try:
            var imp = read_table(path)
            var sheet = Sheet(imp.scan.value()) if imp.streamed() else Sheet(imp.table)
            imp.let_go()  # (the sheet holds the table now; the import keeps only what it showed)
            var shapes = List[List[Float64]]()
            if not sheet.streamed():  # (a histogram reads every row: a streamed file's would take seconds a column)
                for c in range(sheet.stored()):
                    try:
                        shapes.append(shape_of(sheet, c))
                    except:
                        shapes.append(List[Float64]())
            self.imported(path, imp^, sheet^, shapes^)
        except e:
            self.message = String(e)
            self.say(Activity.error("Couldn't open " + file_name(path), "it isn't a table"))  # (stays until it's seen: the reason is in the status bar)
        self.version += 1

    def document_landed(mut self, path: String, mut doc: OpenedDocument) raises:
        """An omxplorer document that was read takes over: its table, its cards and Report, and what it names is opened in turn."""
        var data_dir = environment("OMX_DATA_DIR")
        self.use_table(doc.take_sheet())
        self.doc_path = path
        self.ref_only_source = doc.inv.source_ref if doc.inv.ref_only else String("")
        var orig = resolve_data_path(doc.inv.source_ref, data_dir) if (data_dir != "" and doc.inv.source_ref != "") else String("")
        if orig == "" and not self.public and doc.inv.source_abs != "":
            orig = doc.inv.source_abs
        if orig != "" and self.path_allowed(orig) and file_exists(orig):
            self.data_source = orig
        else:
            self.data_source = path
        self.source = path
        self.name = file_stem(path)
        remember(APP, path, self.recent)
        self.to_sheet()
        # Clear stale docs and links from any prior open so re-opening never duplicates them
        self.docs = List[DocumentSet]()
        self.doc_feeds = List[FolderFeed]()
        self.doc_opening = None
        self.doc_opening_path = ""
        self.links = Links(LINKS_MSG)
        if len(doc.tab_names) > 0 and doc.tab_names[0] != "":  # (the tabs' names as saved)
            self.sheet_name = doc.tab_names[0]
        if len(doc.tab_names) > 1 and doc.tab_names[1] != "":
            self.report_name = doc.tab_names[1]
        self.objects = doc.objects.copy()  # the sheet's charts and pivots, and the Report, as they were saved
        self.tiles = doc.tiles.copy()
        self.board_tiles = BoardTiles(TILE_MIN_W, TILE_MIN_H)
        self.fb = FreeBoard(FREE_MIN_W, FREE_MIN_H)
        self.free = len(doc.canvas) >= 6  # (goal 78: a free canvas as it was saved; an older file opens tiled, as before)
        if self.free:
            self.fb.set_zoom(doc.canvas[0])
            self.table_x = doc.canvas[1]
            self.table_y = doc.canvas[2]
            self.table_w = doc.canvas[3]
            self.table_h_set = doc.canvas[4]
            self.table_touched = doc.canvas[5] != 0
            self.fb.seen = self.card_tags()
        self.filter = doc.filter.copy()
        self.begin_restore(doc.take_investigation(), data_dir)
        self.refresh()
        var msg = "Opened " + file_name(path) + " · " + grouped(self.frame.rows()) + " rows"
        if len(self.restore_missing) > 0:
            msg += " (" + String(len(self.restore_missing)) + " missing ref" + ("s" if len(self.restore_missing) != 1 else "") + ")"
        var waits = self.frame.waiting_words()
        if waits != "":
            msg += " · " + waits
        self.message = msg

    def open_media(mut self, path: String, card_w: Int = 0):
        """A video or picture as a card on the sheet: beside the table on a sheet of its own (a blank one, made now), below
        what is there on a sheet already open (as a new chart goes); `card_w` > 0: at most that wide there."""
        if not self.path_allowed(path):
            self.message = "That file isn't part of this shared investigation"
            self.version += 1
            return
        var fresh = self.screen != SHEET or not self.has_table
        if fresh:
            self.open_blank()
            if self.screen != SHEET:
                return
        var width = self.sheet_width()
        var w = min(MEDIA_W, max(width - 360, 320))
        if card_w > 0 and not fresh:
            w = min(card_w, w)
        var spot = (0, 0)
        if not fresh:  # (cards are placed like charts: where nothing is, tables and videos included)
            spot = self.free_place(w, w * 9 // 16 + 132)
        try:
            var k = self.media.add(path, spot[0], spot[1], w)
            self.sidecar_auto_open(SC_VIDEO)
            if self.media.cards[k].kind == OBJ_VIDEO:  # (two quiet actions: the rows it holds, and a reel of some of them)
                var n = self.video_number(k)
                var tail = "" if n == 0 else "-" + String(n + 1)
                self.media.cards[k].actions.append(CardAction("Analyze", "zap", "analyze" + tail, "Find what's in the video, frame by frame: the rows land on the sheet as a table"))
                self.media.cards[k].actions.append(CardAction("Make a reel", "video", "make-reel" + tail, "Cut the frames where a column of the analysis is true into a new video: faces blurred, a caption burned in"))
                self.media.cards[k].actions.append(CardAction("Edit", "sliders-horizontal", "edit" + tail, "Open the editor: a filmstrip timeline with the analysis and the log as lanes; split, trim, cut by a sentence, export"))
            if fresh:  # (the blank table sits beside the card, as tall as it: the video and its numbers side by side)
                self.table_x = w + 16
                self.table_w = max(width - w - 16, 320)
                self.table_h_set = self.media.cards[k].h - TABLE_FRAME
                self.sheet_name = file_stem(path)
                self.name = file_stem(path)
            self.reveal = 1 + len(self.objects) + k  # (child 0 is the table, then the objects, then the cards)
            self.reveal_count += 1
            self.message = "Opened " + file_name(path) + " · " + self.media.cards[k].facts()
            remember(APP, path, self.recent)
        except e:
            self.message = String(e)
            self.say(Activity.error("Couldn't open " + file_name(path), "it isn't a video or picture"))
        self.version += 1

    def poll_media(mut self) -> Bool:
        """The cards' decoders' news (media.poll); a card whose opening just ended replaces the status bar's
        "Opened x · opening…" with what it is, unless something has been said since (D-5807: it stayed "opening…"
        after the picture showed, on Linux and the Mac alike: the message was written once, at add). Every poll of
        the cards goes through here, so no card's `opened` is missed. True when something changed."""
        var changed = self.media.poll()
        for k in self.media.opened:
            var name = file_name(self.media.cards[k].path)
            if self.message == "Opened " + name + " · opening…":
                if self.media.cards[k].problem() != "":
                    self.message = "Couldn't open " + name
                else:
                    self.message = "Opened " + name + " · " + self.media.cards[k].facts()
                changed = True
        if self.apply_pending_tour_seek():
            changed = True
        if self.apply_restore_seeks():
            changed = True
        if self.sync_time_tables():
            changed = True
        if len(self.media.opened) > 0 and self.story.tour_active:
            self.tour_layout()
        return changed

    def apply_pending_tour_seek(mut self) -> Bool:
        """Applies a queued tour video pause+seek as soon as the video card's decoder probe is ready."""
        if self.tour_seek_pending < 0:
            return False
        for v in range(len(self.media)):
            if self.media.cards[v].kind == OBJ_VIDEO and self.media.cards[v].player and self.media.cards[v].ready():
                var target = self.tour_seek_pending
                self.tour_seek_pending = -1.0
                self.media.cards[v].player.value().seek(target)
                if self.story.tour_active and self.starter.has_tour() and self.starter.steps[self.story.step(self.starter)].play:
                    self.media.cards[v].player.value().state.play()
                else:
                    self.media.cards[v].player.value().state.pause()
                _ = self.sync_time_tables()
                return True
        return False

    def sync_time_tables(mut self, force: Bool = False, reveal: Bool = False) -> Bool:
        """Selects & scrolls the nearest timestamp row in any TableCard linked via LINK_TIME to an open video card.
        By default (`force=False`), skips playing videos so continuous playback does not churn large telemetry tables;
        pass `force=True` on an explicit scrub so the highlighted row follows immediately."""
        var moved = False
        for v in range(len(self.media)):
            if self.media.cards[v].kind == OBJ_VIDEO and self.media.cards[v].player and self.media.cards[v].ready():
                var t = self.media.cards[v].player.value().state.t()
                if not force and self.media.cards[v].player.value().state.playing:  # (the walkthrough's log is one short run: it keeps up, four times a second)
                    if not self.tour_focused() or abs(t - self.story_time) < 0.25:
                        continue
                self.story_time = t
                var follows = self.links.follow(Selection.at_time(self.media.cards[v].title(), t))
                if self.tables.follow_time(follows, reveal=reveal) > 0:
                    moved = True
        return moved

    def video_number(self, k: Int) -> Int:
        """Card k is the how-manyth video card (0: the first), which names its actions for an agent (analyze, analyze-2)."""
        var n = 0
        for j in range(k):
            if self.media.cards[j].kind == OBJ_VIDEO:
                n += 1
        return n

    def card_of(self, path: String) -> Int:
        """The video card showing `path`, else -1."""
        for k in range(len(self.media)):
            if self.media.cards[k].path == path:
                return k
        return -1

    def every(self) -> List[Every]:
        """The public copy's question budget (goal 62 M7): while a question runs, a tick twice a second checks its time."""
        var out = List[Every]()
        if self.public and self.work.running_query():
            out.append(Every(500, BUDGET_TICK))
        return out^

    def open_types(self) -> String:
        """What the pickers offer: the public copy opens only what its host checks (CSV, Parquet, video)."""
        return ".csv,.tsv,.txt,.parquet,.mp4,.mov,.m4v,.webm" if self.public else OPEN_TYPES

    def hosted(mut self, documents: String, public: Bool):
        """The web host's word (App.hosted): this visitor's own documents folder, and whether it's the public copy."""
        self.docs_dir = documents
        self.public = public

    def path_allowed(self, path: String) -> Bool:
        """When a per-session allowlist is active (`has_allowed_paths`), only canonical realpaths inside the listed paths
        or folders (or this session's own documents/uploads folders) may be opened; blocks traversal and symlink escapes."""
        if not self.has_allowed_paths:
            return True
        var p = String(path.strip())
        if p == "" or p.find("\x00").or_else(-1) >= 0:
            return False
        if p == ".." or p.startswith("../") or p.endswith("/..") or p.find("/../").or_else(-1) >= 0:
            return False
        var file = media_span(p).file  # (a part of a video, "a.mp4#t=1,2", is judged by its file: the whole name is no file's)
        if file != p:
            if not self.path_allowed(file):
                return False
            if libc.realpath(p) == "":
                return True
        var canon = libc.realpath(p)
        # If the file exists on disk, realpath resolves all symlinks; if missing (e.g. not yet created), fail closed unless under lexical check without symlinks
        var check = canon if canon != "" else p
        var own = List[String]()
        own.append(self.documents())
        own.append(self.documents().replace("/documents/", "/uploads/"))
        for f in own:
            if f != "":
                var fc = libc.realpath(String(f.rstrip("/")))
                var fp = (fc + "/") if fc != "" else (String(f.rstrip("/")) + "/")
                if check.startswith(fp):
                    return True
        for a in self.allowed_paths:
            if a.endswith("/"):
                if check.startswith(a):
                    return True
            else:
                if check == a:
                    return True
        return False

    def open_document(mut self, path: String):
        """App.open_document: open a .omx investigation or data file directly in this session, or a fleet the server read (its
        story.json, S2). Only the host asks here, by a name it looked up: a story.json a person uploads or picks is a file
        like any other (open_path), so nobody's file sets off a story."""
        if path == "" or not self.path_allowed(path):
            return
        if not path.endswith("/story.json"):
            self.open_path(path)
            return
        try:
            self.starter = Starter.read(String(path[byte = : path.byte_length() - 11]))
            self.fleet_cams = List[FleetCamera]()
            self.fleet_hero = ""
            self.fleet_data = ""
            self.fleet_unread = List[NotRead]()
            self.fleet_problems = List[String]()
            self.start_story()  # (each of its files is asked for by path again)
        except e:
            self.message = String(e)
            self.version += 1

    def set_allowed_paths(mut self, paths_json: String):
        """App.set_allowed_paths: restrict external file reads in this session to a JSON list of canonical paths."""
        self.allowed_paths = List[String]()
        if paths_json == "":
            self.has_allowed_paths = False
            return
        self.has_allowed_paths = True
        try:
            var j = Json.parse(paths_json)
            for k in range(j.size(0)):
                var p = String(j.text(j.at(0, k)).strip())
                if p != "" and p.find("\x00").or_else(-1) < 0 and not (p == ".." or p.startswith("../") or p.endswith("/..") or p.find("/../").or_else(-1) >= 0):
                    self.allowed_paths.append(p^)
        except:
            pass

    def hand_over(mut self, path: String):
        """A file or folder made for the person to keep: on the public copy the host sends it as a download (App.take_download)."""
        if self.public:
            self.handover = path

    def take_download(mut self) -> String:
        var h = self.handover
        self.handover = ""
        return h

    def documents(self) -> String:
        """Where Save, Export CSV and reels put files (the web host's folder for this visitor, else OMX_DOCUMENTS), made when missing."""
        var d = self.docs_dir if self.docs_dir != "" else environment("OMX_DOCUMENTS", environment("HOME", ".") + "/Documents/omxplorer")
        try:
            make_dir(d)
        except:
            pass
        return d

    def add_table_file(mut self, path: String):
        """Insert > Table…: a CSV or Parquet file as a table card beside what's on the sheet (the sheet's own table stays).
        Read, parsed and its grid measured in a job (mojoui.tablejobs): table_landed places it when it ends."""
        if not self.path_allowed(path):
            self.message = "That file isn't part of this shared investigation"
            self.version += 1
            return
        if self.work.insert(path, self.pal):
            self.message = "Reading " + file_name(path) + "…"
            self.say(Activity.running("Reading " + file_name(path), 0.0, "in the background"))
        else:
            self.message = self.work.problem
            self.work.problem = ""
        self.version += 1

    def table_landed(mut self, var f: TableFile):
        """A table file's card, read off the UI thread: beside what's on the sheet; a log (time, lat, lon) gets its chart
        and map first, right under its video."""
        var path = f.path
        try:
            var w = self.card_width(f.card.sheet.columns())
            var is_log = Bool(f.log)
            var h = 240 if is_log else 320  # (a log's rows matter less than its chart: a shorter card)
            if is_log:  # (its chart and map first, right under its video; the rows go where there's room)
                self.add_track(file_stem(path), f.log.take())
            var spot = self.free_place(w, h)
            var k = self.tables.adopt(f^.take_card(), spot[0], spot[1], w, h)
            if self.restore_table_active:
                var ref_t = self.restore_table_active.take()
                self.tables.cards[k].name = ref_t.name if ref_t.name != "" else self.tables.cards[k].name
                self.tables.cards[k].x = ref_t.x
                self.tables.cards[k].y = ref_t.y
                self.tables.cards[k].w = ref_t.w
                self.tables.cards[k].h = ref_t.h
                self.tables.cards[k].source = path
                if ref_t.note != "":
                    self.tables.cards[k].note = ref_t.note
                self.advance_restore()
            if not is_log:
                self.reveal_table(k)
            self.message = "Added " + file_name(path) + " · " + self.tables.cards[k].facts()
            self.say(Activity.done(file_stem(path), self.tables.cards[k].facts()))
        except e:
            self.message = "Couldn't add " + file_name(path) + ": " + String(e)
            self.say(Activity.error("Couldn't add " + file_name(path), String(e)))
            if self.restore_table_active:
                var ref_t = self.restore_table_active.take()
                self.restore_missing.append(ref_t.source_ref if ref_t.source_ref != "" else ref_t.name)
                self.advance_restore()
        self.version += 1
        self.story_table_over(path)

    def story_table_over(mut self, path: String):
        """One of the starter's tables was read, or couldn't be: the next one's turn, then the rest of the story."""
        if self.story.phase == STORY_TABLES:
            for t in self.starter.tables:
                if path == self.starter.path(t):
                    self.story.tables_landed += 1
            if self.story.tables_landed >= len(self.starter.tables):
                self.story_tables_read()
            else:
                self.add_table_file(self.starter.path(self.starter.tables[self.story.tables_landed]))

    def take_index(mut self):
        """A log's key index that finished building: kept; the slice asked for meanwhile runs now."""
        if not self.log_index_job or self.log_index_job.value().poll() == JOB_RUNNING:
            return
        var job = self.log_index_job.take()
        try:
            var ix = job.result()
            if self.trace:
                print("JOB: index landed " + self.log_index_table + "." + ix.column + " " + grouped(len(ix.count)) + " keys, " + grouped(ix.rows) + " rows in "
                      + fixed(ix.milliseconds, 1) + " ms" + (" (grouped)" if ix.grouped else " (not grouped)") + (" " + ix.problem if ix.problem != "" else String("")), flush=True)
            self.log_index = ix^
        except e:
            self.message = "Couldn't index " + self.log_index_table + ": " + String(e)
            self.pending_slice = None
            return
        if self.pending_slice:
            var f = self.pending_slice.take()
            if not self.key_linked(f.table, f.column):  # (unlinked while its index was built: nothing to slice)
                return
            var said = self.follow_log(f)
            if said != "":
                self.message = said
            self.version += 1

    def take_table_work(mut self):
        """What the table jobs finished (a file's card, a query's answer, an export): placed now, on the UI thread."""
        self.take_index()
        var reading = self.work.inserting()
        var f = self.work.take_file()
        var landed = Bool(f)
        if f:
            self.table_landed(f.take())
        elif self.restore_table_active and not Bool(self.work.file):
            # Active restore file job finished without returning a file (failed/cancelled): clear and continue
            var ref_t = self.restore_table_active.take()
            self.restore_missing.append(ref_t.source_ref if ref_t.source_ref != "" else ref_t.name)
            self.advance_restore()
        var asked = self.work.running_query()
        var a = self.work.take_answer()
        if a:
            self.answer_landed(a.take())
            self.ask_story_run()
        elif asked and not self.work.running_query():  # (it failed, or was stopped: what waited for it is asked now)
            if self.work.problem != "":  # (said before the next one is asked: it takes the question's name)
                self.question_failed(self.work.problem.copy())
            self.ask_story_run()
            if self.story.tour_active and not self.story_asks(self.query_name):  # (the walkthrough's own failed one isn't asked again)
                self.ask_tour_question()
        var sa = self.work.take_script()
        if sa:
            self.script_landed(sa.take())
        var x = self.work.take_export()
        if x:
            self.message = "Exported " + file_name(x.value().path) + (", downloading" if self.public else " to your documents")
            self.hand_over(x.value().path)
            self.say(Activity.done(file_name(x.value().path), grouped(x.value().rows) + " rows exported"))
            self.version += 1
        if self.work.problem != "":
            if self.query_open:
                self.query_said = self.work.problem
            if self.script.open:
                self.script.said = self.work.problem
            self.message = self.work.problem
            self.say(Activity.error("Couldn't finish", self.work.problem))
            if reading != "" and self.work.inserting() == "" and not landed:
                if self.story.phase == STORY_TABLES:
                    self.story.refused.append(self.work.problem.copy())
                self.story_table_over(reading)
            self.work.problem = ""
            self.version += 1
        if not self.restore_table_active and not Bool(self.work.file) and (len(self.restore_tables) > 0 or len(self.restore_docs) > 0):
            self.advance_restore()

    def free_place(self, w: Int, h: Int, but: Int = -1) -> Tuple[Int, Int]:
        """Where a new w × h card goes: the first spot nothing on the sheet covers, below the table (`but`: an object
        that's moving, not in its own way)."""
        var taken = List[SheetObject]()
        for k in range(len(self.objects)):
            if k != but:
                taken.append(self.objects[k].copy())
        for k in range(len(self.media)):
            ref c = self.media.cards[k]
            taken.append(SheetObject.chart(0, 0, c.x, c.y, c.w, c.h))
        for k in range(len(self.tables)):
            ref t = self.tables.cards[k]
            taken.append(SheetObject.chart(0, 0, t.x, t.y, t.w, t.h))
        for k in range(len(self.tracks)):
            ref r = self.tracks.cards[k]
            taken.append(SheetObject.chart(0, 0, r.x, r.y, r.w, r.h))
        for k in range(len(self.docs)):
            ref d = self.docs[k].card
            taken.append(SheetObject.chart(0, 0, d.x, d.y, d.w, d.h))
        taken.append(SheetObject.chart(0, 0, self.table_x, self.table_y, self.table_w if self.table_w > 0 else self.sheet_width(), self.table_h() + TABLE_FRAME))  # (its frame: as tall as a card beside it)
        return free_spot(taken, -16, self.sheet_width(), w, h)

    def card_width(self, columns: Int) -> Int:
        """A new table card's width: room for its columns, between 360 and 640 points."""
        return min(max(columns * 120 + 100, 360), 640)

    def reveal_table(mut self, k: Int):
        if self.story.tour_active:
            return
        self.reveal = 1 + len(self.objects) + len(self.media) + k  # (child 0 is the table, then the objects, the cards, the tables)
        self.reveal_count += 1

    def add_track(mut self, name: String, var log: TimeSeries):
        """A log beside its video: a card with a chart whose cursor follows the video, and the route's map (under the
        video, as wide as it)."""
        var video = self.tracks.video_for_log(name, self.media.video_paths())
        var w = 720
        var at = self.card_of(video)
        if at >= 0:
            w = self.media.cards[at].w
        var spot = self.free_place(w, TRACK_H)
        if at >= 0:  # (right under its video when that's free: the picture and its numbers in one column)
            ref c = self.media.cards[at]
            var under = self.free_place(w, TRACK_H)
            under = (c.x, c.y + c.h + 16)
            var clear = True
            for k in range(len(self.tables)):
                ref t = self.tables.cards[k]
                if t.x < under[0] + w and under[0] < t.x + t.w and t.y < under[1] + TRACK_H and under[1] < t.y + t.h:
                    clear = False
            for k in range(len(self.media)):
                ref m = self.media.cards[k]
                if k != at and m.x < under[0] + w and under[0] < m.x + m.w and m.y < under[1] + TRACK_H and under[1] < m.y + m.h:
                    clear = False
            if clear:
                spot = under
        try:
            var k = self.tracks.add(name, log^, video, spot[0], spot[1], w, TRACK_H)
            self.sidecar_auto_open(SC_VIDEO)
            self.tracks.cards[k].note = "In step with " + (file_name(video) if video != "" else String("no video yet"))
            self.reveal = 1 + len(self.objects) + len(self.media) + len(self.tables) + k
            self.reveal_count += 1
            if self.trace:
                print("TRACK: " + name + " in step with " + file_name(video))
        except e:
            self.say(Activity.error("Couldn't show the log", String(e)))

    def track_time(self, k: Int) -> Float64:
        """The time of track k's video (its playhead), 0 when it has none."""
        var v = self.card_of(self.tracks.cards[k].video)
        if v >= 0 and self.media.cards[v].player:
            return self.media.cards[v].player.value().state.t()
        return 0.0

    def track_frame(self, k: Int) -> Int:
        var v = self.card_of(self.tracks.cards[k].video)
        if v >= 0 and self.media.cards[v].player:
            return self.media.cards[v].player.value().state.frame
        return 0

    def seek_video(mut self, path: String, t: Float64):
        """The video card showing `path` to time t, as its own scrubber would (its trace says so)."""
        var v = self.card_of(path)
        if v >= 0 and self.media.cards[v].player:
            _ = self.media.update(Event(self.media.msg(v) + PLAYER_SCRUB, String(t), SET_TO))

    def mark_track(mut self, video: String, var marks: List[MapMark]):
        """An inspection's places on its log's map (place_marks)."""
        var k = self.tracks.for_video(video)
        if k >= 0:
            self.tracks.cards[k].marks = marks^

    def place_tables(self) -> List[Tuple[String, Int]]:
        """The inspections on the sheet (places tables): their SQL names and where they are (-1: the sheet's own table,
        else a table card's index)."""
        var out = List[Tuple[String, Int]]()
        if self.has_table and is_places(self.frame):
            out.append((sql_name(self.name), -1))
        for k in range(len(self.tables)):
            if is_places(self.tables.cards[k].sheet):
                out.append((self.tables.sql_name_of(k), k))
        return out^

    def run_compare(mut self):
        """Insert > Compare inspections: the later flight against the earlier one; the assets that got worse land as
        the "worse" table card, with Flight plan as its action."""
        var pl = self.place_tables()
        self.compare_open = False
        if len(pl) < 2:
            self.say(Activity.error("Nothing to compare", "analyze two flights with Assets & defects first"))
            self.version += 1
            return
        var a = pl[min(self.compare_a, len(pl) - 1)]
        var b = pl[min(self.compare_b, len(pl) - 1)]
        if self.comparing:
            self.message = "A comparison is running already"
            self.version += 1
            return
        # (a job over snapshots of the two places tables: mojoui.inspection_tables.compare_job; compare_landed places it)
        if a[1] == -1 and b[1] == -1:
            self.comparing = compare_job(self.frame, self.frame, DRONE_MATCH_M)
        elif a[1] == -1:
            self.comparing = compare_job(self.frame, self.tables.cards[b[1]].sheet, DRONE_MATCH_M)
        elif b[1] == -1:
            self.comparing = compare_job(self.tables.cards[a[1]].sheet, self.frame, DRONE_MATCH_M)
        else:
            self.comparing = compare_job(self.tables.cards[a[1]].sheet, self.tables.cards[b[1]].sheet, DRONE_MATCH_M)
        self.comparing_names = (a[0], b[0])
        self.comparing_t0 = now_ns()
        self.say(Activity.running("Comparing " + a[0] + " and " + b[0], 0.0, "in the background"))
        self.version += 1

    def compare_landed(mut self, var sheet: Sheet):
        """The comparison's "worse" table: a card with Flight plan as its action."""
        var a = self.comparing_names[0]
        var b = self.comparing_names[1]
        try:
            var n = sheet.rows()
            var w = 560
            var spot = self.free_place(w, 260)
            var k = self.tables.add("worse", sheet^, spot[0], spot[1], w, 260, self.font, self.pal)
            self.tables.cards[k].note = a.replace("_places", "") + " → " + b.replace("_places", "")  # (one line: the flights)
            self.tables.cards[k].act_with("Flight plan", "route", "flight-plan", "Write the next flight plan: a waypoint over each asset that got worse (waypoints.csv in your documents)")
            self.reveal_table(k)
            if self.trace:
                print("JOB: compare " + a + " " + b + " " + String(n) + " worse")
            self.message = String(n) + " assets got worse from " + a + " to " + b + " (a new defect, or a bigger one)"
            self.say(Activity.done("worse", String(n) + " assets · " + fixed(Float64(now_ns() - self.comparing_t0) / 1e6, 1) + " ms"))
        except e:
            self.say(Activity.error("Couldn't compare", String(e)))
        self.version += 1

    def write_plan(mut self, k: Int):
        """A worse card's Flight plan: <documents>/waypoints.csv, shown as a card of its own."""
        var path = self.documents() + "/waypoints.csv"
        try:
            var n = flight_plan(path, self.tables.cards[k].sheet, PLAN_ALT_M, "inspect")
            if self.trace:
                print("JOB: flight plan " + String(n) + " waypoints")
            self.add_table_file(path)
            var at = self.tables.find("waypoints")
            if at >= 0:
                self.tables.cards[at].note = "the next flight · " + String(n) + " waypoints at " + fixed(Float64(PLAN_ALT_M), 0) + " m"
            self.message = "Wrote waypoints.csv: " + String(n) + " waypoints, one over each asset that got worse (in your documents)"
        except e:
            self.say(Activity.error("Couldn't write the flight plan", String(e)))
        self.version += 1

    def default_analyzer(self, k: Int) -> Int:
        """The analyzer Analyze starts on card k's video: Assets & defects when a log with positions is in step with it,
        else Objects & codes (the popover offers the others)."""
        var tk = self.tracks.for_video(self.media.cards[k].path)
        if tk >= 0 and self.tracks.cards[tk].series.index("lat") >= 0 and self.tracks.cards[tk].series.index("lon") >= 0:
            return INSPECTION
        return 0

    # ---------- links (mojoui.links, linkdrag, peek) ----------

    def drop_cards(self) -> List[DropCard]:
        """The cards on the sheet as the link UI sees them, in the Board's order: their names as shown, the table their
        columns come from ("" their own), where they are, their index among the Board's children."""
        var out = List[DropCard]()
        var own = self.table_title if self.table_title != "" else self.sheet_name
        out.append(DropCard(own, "", self.table_x, self.table_y, self.table_w if self.table_w > 0 else self.sheet_width(), self.table_h(), 0, False))
        var i = 1
        for k in range(len(self.objects)):
            ref o = self.objects[k]
            var j = self.tables.named(o.source) if o.source != "" else -1
            var title = object_title(o, self.tables.cards[j].sheet) if j >= 0 else object_title(o, self.frame)
            out.append(DropCard(title, o.source if o.source != "" else own, o.x, o.y, o.w, o.h, i, False))  # (a chart or pivot: its table's columns)
            i += 1
        for k in range(len(self.media)):
            ref c = self.media.cards[k]
            var rows = String("")
            if self.video.found_path == c.path:
                var at = self.found_sheet_index()
                rows = own if at == -1 else (self.tables.cards[at].name if at >= 0 else String(""))
            out.append(DropCard(c.title(), rows, c.x, c.y, c.w, c.h, i, c.kind == OBJ_VIDEO))
            i += 1
        for k in range(len(self.tables)):
            ref t = self.tables.cards[k]
            out.append(DropCard(t.name, "", t.x, t.y, t.w, t.h, i, False))
            i += 1
        for k in range(len(self.tracks)):
            ref r = self.tracks.cards[k]
            out.append(DropCard(r.name, r.name if self.tables.find(r.name) >= 0 else String(""), r.x, r.y, r.w, r.h, i, False))  # (its rows' card: the same table)
            i += 1
        for k in range(len(self.docs)):
            ref d = self.docs[k]
            out.append(DropCard(d.name, d.fields_name() if d.is_read() else String(""), d.card.x, d.card.y, d.card.w, d.card.h, i, False))  # (its columns: its fields' table)
            i += 1
        return out^

    def sheet_of(self, c: DropCard) -> Int:
        """Where card c's columns are: -1 the sheet's own table, a table card's index, -2 none (a picture, a video not
        analyzed yet, a chart)."""
        var t = c.table if c.table != "" else c.name
        var own = self.table_title if self.table_title != "" else self.sheet_name
        if c.index == 0 or (t == own and self.has_table):
            return -1
        var k = self.tables.find(t)
        return k if k >= 0 else -2

    def column_dragged(mut self):
        """A table card's column header is being dragged (or was let go): the card under it lights up with its matching
        columns; let go over it, the panel asks to confirm."""
        var k = self.tables.dragged
        var x = self.tables.drag_x
        var y = self.tables.drag_y
        var cards = self.drop_cards()
        if self.tables.drag_state == GRID_HEADER_DRAG and not self.ld.active:
            self.peek.close()
            ref c = self.tables.cards[k]
            self.ld.begin(c.name, "", self.tables.drag_column, column_values(c.sheet, c.sheet.index(self.tables.drag_column)), x, y)
            self.message = "Drop " + self.tables.drag_column + " on a card to link them"
        if self.ld.move(x, y, cards) and self.ld.target >= 0:
            var at = self.sheet_of(cards[self.ld.target])
            if cards[self.ld.target].timed and is_time_column(self.ld.from_column):  # (a clock dropped on a video: a time link)
                self.ld.offer_time()
            elif at == -1:
                self.ld.offer(match_columns(self.ld.values, self.frame))
            elif at >= 0:
                self.ld.offer(match_columns(self.ld.values, self.tables.cards[at].sheet))
        if self.tables.drag_state == GRID_HEADER_DROP:
            if self.ld.drop():
                self.message = "Link " + self.ld.from_column + " to " + self.ld.target_card.name + "?"
            else:
                self.message = "Drop a column on another card that has columns (a video's come with Analyze) to link them"

    def sync_lanes(mut self):
        """Every time link paints: a linked log's first measure under its video, on the video's clock (mojoui.timelane);
        a time link only paints, it joins nothing. A table no key link touches any more follows no recording."""
        for j in range(len(self.tables)):
            if self.tables.cards[j].span_first >= 0 and not self.key_linked(self.tables.cards[j].name, self.tables.cards[j].span_column):
                self.tables.cards[j].clear_span()
        if self.pending_slice and not self.key_linked(self.pending_slice.value().table, self.pending_slice.value().column):
            self.pending_slice = None
        var huge = String("")
        for k in range(len(self.media)):
            if self.media.cards[k].lane:
                self.media.clear_lane(k)
        if self.story.tour_active:
            return
        self.sync_tracks()
        for l in self.links.items:
            if l.kind != LINK_TIME:
                continue
            var v = -1
            var log = String("")
            var offset = l.offset  # (the log's t = the video's t + offset)
            for k in range(len(self.media)):
                if self.media.cards[k].kind == OBJ_VIDEO and self.media.cards[k].player and self.media.cards[k].title() == l.a.card:
                    v = k
                    log = l.b.card
                elif self.media.cards[k].kind == OBJ_VIDEO and self.media.cards[k].player and self.media.cards[k].title() == l.b.card:
                    v = k
                    log = l.a.card
                    offset = -l.offset
            var t = self.tables.find(log)
            if v < 0 or t < 0:
                continue
            var keyed = False  # (a log of many recordings, sliced by a key link: its slice shows on its own card instead)
            for ref kl in self.links.items:
                if kl.kind == LINK_KEY and kl.touches(log):
                    keyed = True
            if keyed:
                continue
            if self.tables.cards[t].sheet.rows() > SCAN_MOST:  # (millions of rows, many recordings: not read whole on the UI thread, and
                huge = log  # one lane of every run means nothing; it hung for minutes)
                if log != self.huge_lane:
                    self.message = (log + " has " + grouped(self.tables.cards[t].sheet.rows()) + " rows: link it to a table by a key "
                                    + "(its run's id) to see one run under the video")
                continue
            try:
                var ts = series_from_sheet(self.tables.cards[t].sheet, self.video_clock(log)[0])  # (the link's own column: offset is on its clock)
                if len(ts.names) > 0:
                    self.media.show_lane(v, TimeLane.of(log, ts, ts.names[0], offset))
            except e:
                self.message = "Couldn't paint " + log + " under the video: " + String(e)
        self.huge_lane = huge

    def sync_tracks(mut self):
        """A log's own card runs on its time link's clock, as its lane under the video and its followed row do; without a
        link it counts from its first row. (A log sliced by a key link has its slice there, already on that clock.)"""
        for k in range(len(self.tracks)):
            var name = self.tracks.cards[k].name
            var t = self.tables.find(name)
            var v = self.time_linked_video(name)
            var linked = v >= 0 and self.media.cards[v].path == self.tracks.cards[k].video
            var clock = self.video_clock(name) if linked else (String(""), 0.0)
            var now = clock[0] + " " + String(clock[1]) if linked else String("")
            if t < 0 or now == self.tracks.cards[k].link or self.tables.cards[t].sheet.rows() > SCAN_MOST:
                continue
            var keyed = False
            for ref kl in self.links.items:
                if kl.kind == LINK_KEY and kl.touches(name):
                    keyed = True
            if keyed:
                continue
            try:
                self.tracks.cards[k].retime(track_series(self.tables.cards[t].sheet, clock[0], clock[1] if linked else Optional[Float64](None)), now)
            except e:
                self.message = "Couldn't put " + name + " on its video's clock: " + String(e)

    def key_linked(self, table: String, column: String) -> Bool:
        """A key link has an end on `table` (its card, or the table it resolved to) at `column`."""
        for ref kl in self.links.items:
            if kl.kind == LINK_KEY and (((kl.a.card == table or kl.a.table_name() == table) and kl.a.column == column)
                                        or ((kl.b.card == table or kl.b.table_name() == table) and kl.b.column == column)):
                return True
        return False

    def make_link(mut self):
        """The panel's Link: the link is made (by a person), the trace says so, the panel lists it."""
        var l = self.ld.link()
        try:
            self.know_tables()
            var i = self.links.add(l)
            self.resolve_links()
            if i >= len(self.links) or not self.links.items[i].same(l):
                self.message = self.links.problem  # (its column isn't in the table it resolved to: unlinked, saying why)
                return
            self.links.problem = String("")
            self.links.notes[i] = l.a.card + " ↔ " + l.b.card + " · " + self.ld.choice().count.text() + " match"
            print(self.ld.line(), flush=True)
            self.message = "Linked " + l.label() + ("" if l.kind == LINK_TIME else " (" + self.ld.choice().count.text() + " match)")
            if l.kind == LINK_TIME:
                self.links.notes[i] = l.b.card + " runs with " + l.a.card + "'s clock"
                self.sync_lanes()
        except e:
            self.message = String(e)

    # ---------- folders of documents (mojoui.documentset), a row followed through the links, Export pack (mojoui.pack) ----------

    def open_documents(mut self, path: String):
        """Insert > Documents…: a folder of PDFs (or one) as a card on the sheet; its first page drawn by a job."""
        if not self.path_allowed(path):
            self.message = "That folder isn't part of this shared investigation"
            self.version += 1
            return
        if self.screen != SHEET:
            self.open_blank()
            if self.screen != SHEET:
                return
        if len(self.docs) >= MAX_DOCS:
            self.message = "Two folders of documents is the most a sheet holds: close one first"
            self.version += 1
            return
        if self.doc_opening:
            self.message = "Still opening " + self.doc_opening_path
            self.version += 1
            return
        try:  # (listing it and opening its first PDF: a job, PyMuPDF's first import alone takes 0.1 s)
            var k = len(self.docs)
            self.doc_opening = open_folder_job(path, DOCS_MSG + k * SET_MESSAGES, DOCS_CANVAS + k)
            self.doc_opening_path = path
            self.say(Activity.running("Opening " + file_name(path), 0.0, "documents"))
        except e:
            self.message = "Couldn't open " + path + ": " + String(e)
        self.version += 1

    def documents_opened(mut self):
        """A folder opened by its job: its card placed on the sheet, its first page drawn by a job."""
        if not self.doc_opening or self.doc_opening.value().poll() == JOB_RUNNING:
            return
        var job = self.doc_opening.take()
        python_reclaim()
        var path = self.doc_opening_path
        var added_doc = False
        try:
            var k = len(self.docs)
            var d = job.result()
            d.msg_base = DOCS_MSG + k * SET_MESSAGES  # (a card closed meanwhile: it takes the next place)
            d.card.msg_base = d.msg_base
            d.card.canvas = DOCS_CANVAS + k
            var spot = self.free_place(d.card.w, d.card.h)
            d.card.x = spot[0]
            d.card.y = spot[1]
            self.docs.append(d^)
            added_doc = True
            self.sidecar_auto_open(SC_DOCS)
            self.doc_feeds.append(FolderFeed())
            self.doc_feeds[k].poll(self.docs[k])
            self.reveal = 1 + len(self.objects) + len(self.media) + len(self.tables) + len(self.tracks) + k
            self.reveal_count += 1
            self.message = "Added " + self.docs[k].name + " · " + String(len(self.docs[k].files)) + " documents: say which fields to read, then Read"
            self.say(Activity.done(self.docs[k].name, String(len(self.docs[k].files)) + " documents"))
            if self.trace:
                print("DOCUMENTS: " + self.docs[k].name + " " + String(len(self.docs[k].files)) + " documents", flush=True)
        except e:
            self.message = "Couldn't open " + file_name(path) + ": " + String(e)
            self.say(Activity.error("Couldn't open " + file_name(path), String(e)))
        self.version += 1
        if self.restore_doc_active:
            var ref_d = self.restore_doc_active.take()
            if added_doc and len(self.docs) > 0:
                ref doc = self.docs[len(self.docs) - 1]
                doc.card.x = ref_d.x
                doc.card.y = ref_d.y
                doc.card.w = ref_d.w
                doc.card.h = ref_d.h
                if 0 <= ref_d.file_idx < len(doc.files):
                    doc.at = ref_d.file_idx
                if ref_d.page >= 0:
                    doc.card.page = ref_d.page
            else:
                self.restore_missing.append(ref_d.source_ref if ref_d.source_ref != "" else ref_d.name)
            self.advance_restore()
        if self.story.phase == STORY_DOCS:
            self.story_ready()

    def _resolve_ref_path(self, ref_path: String, abs_path: String, data_dir: String) -> String:
        var p = resolve_data_path(ref_path, data_dir) if (data_dir != "" and ref_path != "") else String("")
        if p == "" and not self.public and abs_path != "":
            p = abs_path
        if p != "" and self.path_allowed(p) and file_exists(p):
            return p^
        return String("")

    def begin_restore(mut self, var inv: Investigation, data_dir: String):
        """Restore format-3 investigation state: synchronous items immediately, async table/doc files queued in order."""
        self.restore_tables = List[SavedTableRef]()
        self.restore_table_active = None
        self.restore_docs = List[SavedDocRef]()
        self.restore_doc_active = None
        self.restore_tracks = List[SavedTrackRef]()
        self.restore_links = List[SavedLink]()
        self.restore_card_objects = List[SavedCardObject]()
        self.restore_card_tiles = List[SavedCardTile]()
        self.restore_seeks = List[Tuple[Int, Float64]]()
        self.restore_sidecar_dock = -1
        self.restore_sidecar_tab = 0
        self.restore_data_dir = data_dir
        self.restore_missing = List[String]()
        for m in inv.missing_refs:
            self.restore_missing.append(m)
        if inv.format_version < FORMAT_INV:
            return
        # Restore QueryBook
        if len(inv.queries) > 0:
            self.qb = QueryBook()
            for q in inv.queries:
                var sq = SavedQuery(q.name, q.sql)
                sq.ask = q.ask
                sq.result_table = q.result_table
                self.qb.queries.append(sq^)
            self.qb.active = max(0, min(inv.qb_active, len(self.qb.queries) - 1))
            self.qb.next_num = len(self.qb.queries) + 1
        # Restore destination; defer sidecar dock/tab until after media & docs finish opening
        if inv.dest == DEST_DATA or inv.dest == DEST_QUERIES or inv.dest == DEST_REPORT:
            self.dest = inv.dest
        if inv.sidecar_mode == DOCK_OFF or inv.sidecar_mode == DOCK_RIGHT or inv.sidecar_mode == DOCK_BOTTOM:
            self.restore_sidecar_dock = inv.sidecar_mode
        if inv.sidecar_tab == SC_VIDEO or inv.sidecar_tab == SC_SIGNALS or inv.sidecar_tab == SC_DOCS or inv.sidecar_tab == SC_CHARTS:
            self.restore_sidecar_tab = inv.sidecar_tab
        # Restore secondary tables: inline immediately, external queued
        for t in inv.tables:
            if t.inline_json != "":
                try:
                    var sh = deserialize_inline_table(Json.parse(t.inline_json), 0, False)
                    var k = self.tables.add(t.name, sh^, t.x, t.y, t.w, t.h, self.font, self.pal)
                    self.tables.cards[k].note = t.note if t.note != "" else t.sql
                    self.tables.cards[k].old_answer = t.old_answer
                    var resolved_src = self._resolve_ref_path(t.source_ref, t.abs_path, data_dir)
                    if resolved_src != "":
                        self.tables.cards[k].source = resolved_src
                except:
                    self.restore_missing.append(t.name)
            else:
                var p = self._resolve_ref_path(t.source_ref, t.abs_path, data_dir)
                if p != "":
                    var item = t.copy()
                    item.abs_path = p
                    self.restore_tables.append(item^)
                else:
                    self.restore_missing.append(t.source_ref if t.source_ref != "" else t.name)
        # Restore media cards + queue playhead seeks by card index
        for m in inv.media:
            var p = self._resolve_ref_path(m.source_ref, m.abs_path, data_dir)
            if p != "":
                var before = len(self.media)
                self.open_media(p, card_w=m.w)
                if len(self.media) > before:
                    var k = len(self.media) - 1
                    self.media.cards[k].name = m.name
                    self.media.cards[k].x = m.x
                    self.media.cards[k].y = m.y
                    self.media.cards[k].w = m.w
                    self.media.cards[k].h = m.h
                    if m.time > 0.0:
                        self.restore_seeks.append((k, m.time))
            else:
                self.restore_missing.append(m.source_ref if m.source_ref != "" else m.name)
        # Queue document folders
        for d in inv.docs:
            var p = self._resolve_ref_path(d.source_ref, d.abs_path, data_dir)
            if p != "":
                var item = d.copy()
                item.abs_path = p
                self.restore_docs.append(item^)
            else:
                self.restore_missing.append(d.source_ref if d.source_ref != "" else d.name)
        # Queue tracks, links, card objects, and card tiles for after cards finish landing
        for tr in inv.tracks:
            self.restore_tracks.append(tr.copy())
        for l in inv.links:
            self.restore_links.append(l.copy())
        for co in inv.card_objects:
            self.restore_card_objects.append(co.copy())
        for ct in inv.card_tiles:
            self.restore_card_tiles.append(ct.copy())
        self.advance_restore()

    def advance_restore(mut self):
        """Drive the format-3 restore queue: start next async table or doc job; once empty, wire tracks, links, card charts/tiles & sidecar."""
        while not self.restore_table_active and len(self.restore_tables) > 0:
            if Bool(self.work.file):
                return
            var next_t = self.restore_tables.pop(0)
            var p = next_t.abs_path
            if self.work.insert(p, self.pal):
                self.restore_table_active = next_t^
                return
            self.restore_missing.append(next_t.source_ref if next_t.source_ref != "" else next_t.name)
        if self.restore_table_active:
            return
        while not self.restore_doc_active and len(self.restore_docs) > 0:
            if self.doc_opening:
                return
            var next_d = self.restore_docs.pop(0)
            var p = next_d.abs_path
            self.restore_doc_active = next_d^
            self.open_documents(p)
            if self.doc_opening:
                return
            # open_documents returned early (e.g. MAX_DOCS or path_allowed): clear active and keep draining
            var failed = self.restore_doc_active.take()
            self.restore_missing.append(failed.source_ref if failed.source_ref != "" else failed.name)
        if self.restore_doc_active:
            return
        # Restore track cards from matching restored tables (including inline logs <= 2,000 rows)
        if len(self.restore_tracks) > 0:
            for tr in self.restore_tracks:
                var existing = -1
                for k in range(len(self.tracks)):
                    if self.tracks.cards[k].name == tr.name:
                        existing = k
                        break
                if existing >= 0:
                    self.tracks.cards[existing].x = tr.x
                    self.tracks.cards[existing].y = tr.y
                    self.tracks.cards[existing].w = tr.w
                    self.tracks.cards[existing].h = tr.h
                    if 0 <= tr.metric < len(self.tracks.cards[existing].metrics):
                        self.tracks.cards[existing].metric = tr.metric
                    continue
                var ti = self.tables.named(tr.name)
                if ti >= 0:
                    try:
                        var ts = track_series(self.tables.cards[ti].sheet)
                        var vid = self._resolve_ref_path(tr.video_ref, "", self.restore_data_dir)
                        if vid == "":
                            vid = self.tracks.video_for_log(tr.name, self.media.video_paths())
                        var k = self.tracks.add(tr.name, ts^, vid, tr.x, tr.y, tr.w, tr.h)
                        if 0 <= tr.metric < len(self.tracks.cards[k].metrics):
                            self.tracks.cards[k].metric = tr.metric
                    except:
                        pass
            self.restore_tracks = List[SavedTrackRef]()
        # All cards landed: apply saved links
        if len(self.restore_links) > 0:
            for l in self.restore_links:
                try:
                    _ = self.links.add(Link(l.kind, End(l.a_card, l.a_col, l.a_table), End(l.b_card, l.b_col, l.b_table),
                                            l.by, l.scale, l.offset, l.scale_y, l.offset_y))
                except:
                    pass
            self.restore_links = List[SavedLink]()
        # Restore card-sourced charts & pivots
        if len(self.restore_card_objects) > 0:
            for co in self.restore_card_objects:
                var ti = self.tables.named(co.source)
                if ti < 0:
                    continue
                ref sh = self.tables.cards[ti].sheet
                var vc = sh.index(co.value_col)
                var gc = sh.index(co.group_col)
                var ac = sh.index(co.across_col) if co.across_col != "" else -1
                if vc < 0 or gc < 0:
                    continue
                var obj = SheetObject.chart(vc, gc, co.x, co.y, co.w, co.h)
                obj.kind = co.kind
                obj.across = ac
                obj.style = co.style
                obj.combine = co.combine
                obj.order = co.order
                obj.top = co.top
                obj.part = co.part
                obj.source = co.source
                obj.source_names = [co.value_col, co.group_col, co.across_col]
                try:
                    compute(obj, sh)
                except:
                    pass
                self.objects.append(obj^)
            self.restore_card_objects = List[SavedCardObject]()
        # Restore card-sourced report tiles
        if len(self.restore_card_tiles) > 0:
            for ct in self.restore_card_tiles:
                var ti = self.tables.named(ct.source)
                if ti < 0:
                    continue
                ref sh = self.tables.cards[ti].sheet
                var cc = sh.index(ct.col_name)
                var gc = sh.index(ct.group_name) if ct.group_name != "" else -1
                if cc < 0:
                    continue
                var tile = new_tile(ct.kind, cc, gc)
                tile.source = ct.source
                tile.chart.combine = ct.combine
                tile.chart.order = ct.order
                tile.chart.top = ct.top
                tile.chart.part = ct.part
                try:
                    compute_tile(tile, sh, ReportFilter(-1, 0))
                except:
                    pass
                self.tiles.append(tile^)
            self.restore_card_tiles = List[SavedCardTile]()
        # Restore sidecar dock/tab last so sidecar_auto_open during card restores cannot clobber it
        if self.restore_sidecar_dock >= 0:
            self.sidecar.dock = self.restore_sidecar_dock
            self.sidecar.tab = self.restore_sidecar_tab
            self.restore_sidecar_dock = -1
        self.know_tables()

    def apply_restore_seeks(mut self) -> Bool:
        """Apply queued video playheads from a format-3 .omx by card index once each video card's probe lands."""
        if len(self.restore_seeks) == 0:
            return False
        var remaining = List[Tuple[Int, Float64]]()
        var changed = False
        for item in self.restore_seeks:
            var idx = item[0]
            if idx < 0 or idx >= len(self.media):
                continue  # card was removed: drop stale entry
            if self.media.cards[idx].problem() != "" or not self.media.cards[idx].player:
                continue  # failed or non-video card: drop entry
            if self.media.cards[idx].player.value().ready():
                self.media.cards[idx].player.value().seek(item[1])
                self.media.cards[idx].player.value().state.pause()
                changed = True
            else:
                remaining.append(item)
        self.restore_seeks = remaining^
        return changed

    # ---------- the starter's story & walkthrough (mojoui.starterpanel) ----------

    def start_story(mut self):
        """Starts the starter: 0-click walkthrough when `starter.has_tour()`, else the classic set-up chain."""
        if not self.starter.has():
            return
        self.story.begin(self.starter)
        self.links_open = False
        self.inspector_open = self.story.inspector_open
        if self.trace:
            print("STORY: start " + self.starter.title + (" (guided tour)" if self.story.tour_active else ""), flush=True)
        self.open_path(self.starter.path(self.starter.sheet))

    def story_sheet_read(mut self):
        """The sheet is read: enters Step 1 immediately when `tour_active`, else runs the classic table/doc chain."""
        self.to_sheet()
        if self.fleet_t0 > 0 and self.trace:
            print("FLEET: first rows (" + String(self.frame.rows()) + ") " + fixed(Float64(now_ns() - self.fleet_t0) / 1e6, 0) + " ms after it was asked for", flush=True)
        self.fleet_t0 = 0
        if self.story.tour_active:
            self.story.phase = STORY_READY
            self.inspector_open = False
            self.story.inspector_open = False
            self.apply_tour_step()
            return
        self.story.phase = STORY_TABLES
        self.inspector_open = True
        if len(self.starter.tables) > 0:
            self.add_table_file(self.starter.path(self.starter.tables[0]))
        else:
            self.story_tables_read()

    def story_tables_read(mut self):
        """Classic starter chain: opens starter videos, adds links, selects hero row, and opens documents."""
        self.story.phase = STORY_DOCS
        for v in self.starter.videos:
            var path = self.starter.path(v)
            self.open_media(path, 420)
        self.know_tables()
        for text in self.starter.links:
            var tc = text
            self.ensure_link(tc)
        self.resolve_links()
        self.sync_lanes()
        self.story_hero()
        if self.starter.documents != "":
            self.open_documents(self.starter.path(self.starter.documents))
        else:
            self.story_ready()

    def story_follow(mut self, sel: Selection):
        """Another run picked, in the sheet or in an answer that names it: the story's per-run question (its log card, once
        it's there) is asked again for it."""
        if not self.starter.has() or self.name != file_stem(self.starter.sheet) or self.frame.columns() == 0:
            return
        var run = sel.value_of(self.frame.name(0))
        if run == "" or run == self.story_run:
            self.story_run_next = ""
            return
        self.story_run_next = run
        self.ask_story_run()

    def ask_story_run(mut self):
        """Asks for the run picked last (one query runs at a time: an answer that lands asks the next)."""
        if self.story_run_next == "" or self.work.running_query():
            return
        for q in range(len(self.starter.questions)):
            if self.starter.questions[q].follows and self.tables.find(self.starter.questions[q].name) >= 0:
                self.query_ask = ""
                self.query_text = self.starter.questions[q].sql_for(self.starter.hero, self.story_run_next)
                self.query_name = self.starter.questions[q].name
                self.story_run = self.story_run_next
                self.run_query()
                break
        self.story_run_next = ""

    def ensure_link(mut self, text: String):
        try:
            var l = parse_link(text, BY_PERSON)
            for existing in self.links.items:
                if existing.same(l):
                    return
            _ = self.links.add(l)
        except e:
            if self.trace:
                print("STORY: link " + text + ": " + String(e), flush=True)

    def select_hero_row(mut self) -> Int:
        """Selects the starter's hero row in the primary sheet without triggering file links yet; returns 0-based row or -1."""
        if self.starter.hero == "":
            return -1
        var row = -1
        for r in range(self.frame.rows()):
            if self.frame.plain_text(0, r) == self.starter.hero:
                row = r
                break
        if row >= 0:
            self.grid.select(row, 0)
            self.select_cell(row, 0)
        return row

    def story_hero(mut self):
        """The run the story opens on: its row picked, as a tap on it would, so its video and lanes show."""
        var row = self.select_hero_row()
        if row < 0:
            return
        self.grid.reveal_cell(row, 0, self.frame)
        if len(self.links.for_card(self.name)) > 0:
            self.followed_row = row
            self.followed_links = self.links.changed
            self.follow_selection(self.sheet_selection(), -1)

    def story_ready(mut self):
        self.story.phase = STORY_READY
        if self.tables.find("stops") >= 0 and self.tables.find("moments") >= 0:
            self.fleet_ready()
        elif self.is_dataset():
            self.episodes_ready()
        if self.trace:
            print("STORY: ready · " + String(len(self.links)) + " links · " + String(len(self.tables)) + " table cards", flush=True)
        self.say(Activity.done(self.starter.title, "ready: run a question"))
        self.version += 1

    def run_question(mut self, k: Int):
        """The story's question k, as the Query dialog runs it (its words taught with its SQL): the answer is a card."""
        if k < 0 or k >= len(self.starter.questions):
            return
        if self.starter.questions[k].follows:
            self.story_run = self.starter.hero
            self.story_run_next = ""
        self.query_ask = self.starter.questions[k].question
        self.query_text = self.starter.questions[k].sql
        self.query_name = self.starter.questions[k].name
        self.run_query()

    def tour_board_width(self) -> Int:
        """Board width during the guided tour: reserves an 18 px scrollbar gutter on desktop so classic Linux/Windows
        vertical scrollbars never clip full-width cards or trigger horizontal scroll."""
        var w = self.sheet_width()
        if self.tour_focused() and not self.tour_phone():
            return max(260, w - 18)
        return w

    def story_log(self) -> String:
        """The story's per-run question: the card that follows the picked run ("": none)."""
        for q in self.starter.questions:
            if q.follows:
                return q.name
        return ""

    def tour_step_on_run(self) -> Bool:
        """The step is about the one run (the sheet, its video, its log), not about the answers over every run."""
        var log = self.story_log()
        for name in self.starter.steps[self.story.step(self.starter)].questions:
            if name == log:
                return True
        return False

    def apply_tour_step(mut self):
        """Executes the data/media/query transitions for the current walkthrough step."""
        if not self.story.tour_active or not self.starter.has_tour():
            return
        self.peek.close()
        self.sheet_tab = 0
        self.close_panels()
        self.table_touched = True
        var idx = self.story.step(self.starter)
        var hero_row = self.select_hero_row()
        var play = self.starter.steps[idx].play
        self.tour_seek_pending = self.starter.steps[idx].seek
        if self.tour_step_on_run():  # (the hero run's video, linked to its readings: every step so far's links)
            self.know_tables()
            for i in range(len(self.starter.links)):
                var tc = self.starter.links[i]
                if tc.find(".file").or_else(-1) >= 0:
                    self.ensure_link(tc)
            for s_idx in range(idx + 1):
                for l_idx in range(len(self.starter.steps[s_idx].links)):
                    var lc = self.starter.steps[s_idx].links[l_idx]
                    self.ensure_link(lc)
            self.resolve_links()
            if hero_row >= 0 and (len(self.media) == 0 or self.followed_row != hero_row):  # (a tour restarted after another run was picked)
                self.followed_row = hero_row
                self.followed_links = self.links.changed
                self.follow_selection(self.sheet_selection(), -1)
            if self.story_run != "":
                self.story_follow(self.sheet_selection())
        for v in range(len(self.media)):
            if self.media.cards[v].player:
                if play and self.tour_seek_pending < 0:
                    self.media.cards[v].player.value().seek(0.0)
                    self.media.cards[v].player.value().state.play()
                else:
                    self.media.cards[v].player.value().state.pause()
        if self.tour_seek_pending >= 0:
            _ = self.apply_pending_tour_seek()
        _ = self.sync_time_tables()
        self.ask_tour_question()
        self.tour_layout(reveal=True)

    def ask_tour_question(mut self):
        """Runs the step's first question that has no answer card yet (one query runs at a time: an answer that lands asks
        the next). An answer stays on the Board, so going back to its step shows it at once."""
        if not self.starter.has_tour() or self.work.running_query():
            return
        for name in self.starter.steps[self.story.step(self.starter)].questions:
            var q = self.starter.question_index(name)
            if q >= 0 and self.tables.find(name) < 0:
                self.run_question(q)
                return

    def story_asks(self, name: String) -> Bool:
        """The walkthrough's step asks the question `name`."""
        if not self.starter.has_tour():
            return False
        for q in self.starter.steps[self.story.step(self.starter)].questions:
            if q == name:
                return True
        return False

    def place_table(mut self, t: Int, x: Int, y: Int, w: Int, h: Int, reveal: Bool = False):
        ref c = self.tables.cards[t]
        c.x = x
        c.y = y
        c.w = w
        c.h = h
        c.grid.size = (Float64(max(w - 28, 120)), Float64(max(h - 68, 64)))
        if reveal and c.grid.cur_row >= 0:
            c.grid.reveal_cell(c.grid.cur_row, c.grid.cur_col, c.sheet)

    def place_fleet(mut self, x: Int, y: Int, w: Int, h: Int, reveal: Bool = False):
        self.table_x = x
        self.table_y = y
        self.table_w = w
        self.table_h_set = h
        self.grid.size = (Float64(w), Float64(max(h - HEADER_H, 56)))
        if reveal and self.grid.cur_row >= 0:
            self.grid.reveal_cell(self.grid.cur_row, 0, self.frame)

    def place_run(mut self, x: Int, y: Int, w: Int, h: Int, reveal: Bool = False) -> Int:
        """One run's three cards in `w` by `h`: the sheet on the left; on the right its video at its own shape with its log
        under it, so nothing moves while the light goes from one to the next. Returns where they end."""
        var log = self.tables.find(self.story_log())
        if w < 820:  # (narrow: one under the other, what the step lights first)
            var at = y
            for lit in range(2):
                for c in range(3):
                    var on = self.story.focuses(self.starter, "table" if c == 0 else ("episode" if c == 1 else self.story_log()))
                    if on != (lit == 0):
                        continue
                    if c == 0:
                        self.place_fleet(x, at, w, 260, reveal)
                        at += 272
                    elif c == 1:
                        for v in range(len(self.media)):
                            self.media.cards[v].x = x
                            self.media.cards[v].y = at
                            self.media.cards[v].w = w
                            self.media.cards[v].h = self.media.cards[v].height_for(w)
                        at += (self.media.cards[0].h if len(self.media) > 0 else (w - 28) * 9 // 16 + 132) + 12
                    elif log >= 0:
                        self.fit_columns(log, [84.0, 84.0, 84.0, 112.0, 84.0])  # (readable on a phone: it scrolls sideways)
                        self.place_table(log, x, at, w, 240, reveal)
                        at += 252
            return at
        var most = h * 58 // 100
        var vw = min(min(w * 48 // 100, (most - 132) * 16 // 9 + 28), w - 372)
        var vh = self.media.cards[0].height_for(vw) if len(self.media) > 0 else (vw - 28) * 9 // 16 + 132
        var rx = x + w - vw
        for v in range(len(self.media)):
            self.media.cards[v].x = rx
            self.media.cards[v].y = y
            self.media.cards[v].w = vw
            self.media.cards[v].h = vh
        if log >= 0:
            self.fit_columns(log, [76.0, 76.0, 76.0, 100.0, 76.0])
            self.place_table(log, rx, y + vh + 12, vw, max(h - vh - 12, 180), reveal)
        var tall = max(h, vh + 192)
        self.place_fleet(x, y, w - vw - 12, tall, reveal)
        return y + tall + 12

    def place_answers(mut self, names: List[String], x: Int, y: Int, w: Int) -> Int:
        """The answer cards named, side by side (narrow: one under the other). Returns where they end."""
        var on = List[Int]()
        for name in names:
            var t = self.tables.find(name)
            if t >= 0:
                on.append(t)
        var stacked = w < 820
        var each = w if stacked or len(on) == 0 else (w - 12 * (len(on) - 1)) // len(on)
        var at_x = x
        var at_y = y
        var tallest = 0
        for t in on:
            var h = min((100 if each < 480 else 64) + 26 * (self.tables.cards[t].sheet.rows() + 2), 300)  # (a narrow card: its buttons take a row)
            self.place_table(t, at_x, at_y, each, h)
            tallest = max(tallest, h)
            if stacked:
                at_y += h + 12
            else:
                at_x += each + 12
        return at_y if stacked else at_y + (tallest + 12 if tallest > 0 else 0)

    def tour_layout(mut self, reveal: Bool = False):
        """The step's cards where the light goes to them: the run's three, or the answers over the sheet. The rest wait below."""
        if not self.story.tour_active or not self.starter.has_tour() or self.screen != SHEET:
            return
        var board_w = self.tour_board_width()
        var pad = 0 if self.tour_phone() else 2
        var w = max(240, board_w - 2 * pad)
        var bh = self.board_h()
        self.table_touched = True
        var here = List[String]()
        var below: Int
        if self.tour_step_on_run():
            here.append(self.story_log())
            below = self.place_run(pad, pad, w, bh - 2 * pad - 4, reveal)
        else:
            here = self.starter.steps[self.story.step(self.starter)].questions.copy()
            var y = self.place_answers(here, pad, pad, w)
            var fh = max(260, bh - y - 6)
            self.place_fleet(pad, y, w, fh, reveal)
            below = y + fh + 12
            for v in range(len(self.media)):
                self.media.cards[v].x = pad
                self.media.cards[v].y = below
                self.media.cards[v].w = min(420, w)
                self.media.cards[v].h = self.media.cards[v].height_for(self.media.cards[v].w)
                below += self.media.cards[v].h + 12
        self.park(here, pad, below, w)
        self.fb.seen = self.card_tags()

    def park(mut self, shown: List[String], x: Int, y: Int, w: Int):
        """The cards a step doesn't use, out of its way under the rest: the other answers, a visitor's own charts and pivots."""
        var below = y
        for t in range(len(self.tables)):
            if self.tables.cards[t].name not in shown:
                self.place_table(t, x, below, w, 260)
                below += 272
        for k in range(len(self.objects)):
            var r = self.card_rects()[1 + k]
            self.set_card_rect(1 + k, TileRect(x, below, r.w, r.h))
            below += r.h + 12

    def explore_layout(mut self):
        """The workspace the walkthrough leaves: the run's three cards as it showed them, the answers under them."""
        var w = self.sheet_width() - 18 if self.view_w >= STORY_PHONE_W else max(260, self.view_w - 2 * BOARD_PAD)  # (the scroll bar's, as tour_board_width leaves it; a phone: its own width)
        self.table_touched = True
        var y = self.place_run(0, 0, w, max(self.board_h() - 8, 420), True)
        var answers = List[String]()
        for t in range(len(self.tables)):
            if self.tables.cards[t].name != self.story_log():
                answers.append(self.tables.cards[t].name)
        y = self.place_answers(answers, 0, y, w)
        for k in range(len(self.objects)):
            var r = self.card_rects()[1 + k]
            self.set_card_rect(1 + k, TileRect(0, y, r.w, r.h))
            y += r.h + 12
        self.fb.seen = self.card_tags()

    def fit_columns(mut self, t: Int, floors: List[Float64]):
        """Columns no narrower than `floors` or than their headers need (a table whose columns the list counts)."""
        ref g = self.tables.cards[t].grid
        if self.tables.cards[t].sheet.columns() != len(floors):
            return
        for c in range(len(floors)):
            var need = max(floors[c], g.min_widths[c] + 2.0 if c < len(g.min_widths) else floors[c])
            if c >= len(g.widths) or abs(g.widths[c] - need) > 0.5:
                g.set_width(c, need)

    def exit_tour(mut self):
        """Dismisses the walkthrough and leaves all cards, starter links, & tools unlocked in a tidy workspace."""
        self.peek.close()
        self.story.tour_active = False
        self.tour_seek_pending = -1.0
        self.source_card = ""  # (a new pivot reads the sheet again, not the table the tour last had picked)
        self.know_tables()
        var doc_prefix = sql_name(file_stem(self.starter.documents)) + "." if self.starter.documents != "" else String("")
        for i in range(len(self.starter.links)):
            var tc = self.starter.links[i]
            if doc_prefix == "" or tc.find(doc_prefix).or_else(-1) < 0 or len(self.docs) > 0:
                self.ensure_link(tc)
        for s_idx in range(len(self.starter.steps)):
            for l_idx in range(len(self.starter.steps[s_idx].links)):
                var lc = self.starter.steps[s_idx].links[l_idx]
                self.ensure_link(lc)
        self.resolve_links()
        if len(self.media) == 0:
            self.story_hero()
        self.sync_lanes()
        if self.view_w >= 1100:  # (room for the ready questions beside the cards)
            self.open_questions()
        self.explore_layout()

    def open_questions(mut self):
        """The story's ready questions, in the side panel."""
        self.links_open = False
        self.learn.open = False
        self.inspector_open = True
        self.story.inspector_open = True

    def look_panel(mut self):
        """The look around points at the questions: their panel is open (a window that was narrow left it closed)."""
        if self.story.looking < 0 or self.inspector_open and self.story.inspector_open:
            return
        var at = self.story.stop(self.starter)
        if at and "questions" in at.value().focus:
            self.open_questions()

    def lit_tags(self, names: List[String]) -> List[String]:
        """What the walkthrough calls a card by its role, as the view's tag on this screen; anything else is a tag already."""
        var out = List[String]()
        for name in names:
            var tag = name
            if name == self.name:
                tag = "table"
            for k in range(len(self.media)):
                if self.media.cards[k].name == name:
                    tag = "video" + String(k)
            var t = self.tables.find(name)
            if t >= 0:
                tag = "tablecard" + String(t)
            out.append(tag)
        return out^

    def story_stop(self) -> View:
        """The welcome, the walkthrough's stop or the look around's, over the screen."""
        var lit = List[String]()
        var wires = List[String]()
        var at = self.story.stop(self.starter)
        if at:
            lit = self.lit_tags(at.value().focus)
            for w in at.value().wires:  # ("table>episode:run ID", its two ends as tags)
                var ends = w.split(":", 1)
                var two = List[String]()
                for e in String(ends[0]).split(">"):
                    two.append(String(e))
                if len(ends) == 2 and len(two) == 2:
                    var tags = self.lit_tags(two)
                    wires.append(tags[0] + ">" + tags[1] + ":" + String(ends[1]))
        return self.story.stop_view(self.starter, lit, wires, self.public, self.view_w)

    def tour_card_tone(self, role: String) -> Int:
        if not self.tour_focused() or self.story.welcoming:
            return BOARD_PLAIN
        return BOARD_FOCUS if self.story.focuses(self.starter, role) else BOARD_DIM

    def docs_busy(self) -> Bool:
        for k in range(len(self.doc_feeds)):
            if self.doc_feeds[k].busy():
                return True
        return False

    def docs_of(self, message: Int) -> Int:
        for k in range(len(self.docs)):
            if self.docs[k].owns(message):
                return k
        return -1

    def docs_event(mut self, k: Int, event: Event):
        """A folder card's event: its page, its file, its fields, Read (a job), close."""
        _ = self.docs[k].update(event)
        if self.docs[k].closed:
            _ = self.docs.pop(k)
            _ = self.doc_feeds.pop(k)
            for j in range(len(self.docs)):  # (the cards after it take its place: their messages and canvases follow)
                self.docs[j].msg_base = DOCS_MSG + j * SET_MESSAGES
                self.docs[j].card.msg_base = DOCS_MSG + j * SET_MESSAGES
                self.docs[j].card.canvas = DOCS_CANVAS + j
            self.version += 1
            return
        if self.docs[k].read_asked:
            self.doc_feeds[k].read(self.docs[k], OcrModel(TEXT_LAYER) if self.docs[k].reader == READ_TEXT else OcrModel(), self.pal)
            if self.doc_feeds[k].error != "":
                self.message = self.doc_feeds[k].error
                self.doc_feeds[k].error = ""
            else:
                self.say(Activity.running("Reading " + self.docs[k].name, 0.0, String(len(self.docs[k].files)) + " documents · " + self.docs[k].labels_text))
                if self.trace:
                    print("JOB: start read " + self.docs[k].name + " " + String(len(self.docs[k].files)) + " documents · fields " + ", ".join(self.docs[k].columns()[1:].copy()), flush=True)
        if self.docs[k].problem != "":
            self.message = self.docs[k].problem
            self.docs[k].problem = ""
        self.doc_feeds[k].poll(self.docs[k])
        self.version += 1

    def poll_documents(mut self):
        """The folders' jobs: page pictures land, reads report their share, a finished read becomes its fields' table card."""
        self.documents_opened()
        for k in range(len(self.docs)):
            self.doc_feeds[k].poll(self.docs[k])
            if self.docs[k].reading:
                self.island.progress(Float64(max(self.docs[k].card.progress, 0)) / 100.0, String(max(self.docs[k].card.progress, 0)) + "% · reading " + self.docs[k].name, self.font, now_ns())
            var got = self.doc_feeds[k].take_read()
            if got:
                var r = got.take()
                var secs = r.seconds
                var card = r.card.take()
                var words = List[TextTable]()
                while len(r.words) > 0:
                    words.insert(0, r.words.pop())
                self.docs[k].take_read(words^, r.fields.copy())
                var name = self.docs[k].fields_name()
                var at = self.tables.find(name)
                if at >= 0:  # (read again: the old table gives way)
                    self.tables.remove(at)
                try:
                    var w = self.card_width(card.sheet.columns())
                    var spot = self.free_place(w, 320)
                    var t = self.tables.adopt(card^, spot[0], spot[1], w, 320)
                    self.reveal_table(t)
                    var found = 0
                    var total = 0
                    for fs in self.docs[k].fields:
                        for f in fs:
                            total += 1
                            if f.found:
                                found += 1
                    self.message = name + ": " + String(len(self.docs[k].files)) + " documents read, " + String(found) + " of " + String(total) + " fields found"
                    self.say(Activity.done(name, String(found) + " of " + String(total) + " fields · " + fixed(secs, 1) + " s"))
                    if self.trace:
                        print("JOB: landed read " + self.docs[k].name + " " + String(len(self.docs[k].files)) + " documents " + fixed(secs * 1000.0, 1) + " ms (" + String(found) + " of " + String(total) + " fields)", flush=True)
                except e:
                    self.message = "Couldn't show " + name + ": " + String(e)
                self.version += 1
            if self.doc_feeds[k].error != "":
                self.message = self.doc_feeds[k].error
                self.say(Activity.error("Couldn't read " + self.docs[k].name, self.doc_feeds[k].error))
                self.doc_feeds[k].error = ""
                self.version += 1

    def plays_for(self, card: String, names: List[String]) -> List[String]:
        """Per column of table `card` (its columns' names): the card its files play in, through a key link onto that card's
        `file` (fleet.clip = video.file), else "" (goal 78 M3: such a column draws its cells as links)."""
        var out = List[String]()
        for _ in range(len(names)):
            out.append("")
        for ref l in self.links.items:
            if l.kind != LINK_KEY or (l.a.column == "file") == (l.b.column == "file"):
                continue
            var mine = l.a if l.b.column == "file" else l.b
            var player = l.b.card if l.b.column == "file" else l.a.card
            if mine.card != card and mine.table_name() != card:
                continue
            for c in range(len(names)):
                if names[c] == mine.column:
                    out[c] = player
        return out^

    def mark_plays(mut self):
        """Every grid learns which of its columns play in a card (the sheet's and each table card's)."""
        if self.has_table:
            var names = List[String]()
            for c in range(self.frame.columns()):
                names.append(self.frame.name(c))
            var plays = self.plays_for(self.name, names)
            if plays != self.grid.plays:
                self.grid.plays = plays^
                self.grid.redraw()
        for k in range(len(self.tables)):
            var names = List[String]()
            for c in range(self.tables.cards[k].sheet.columns()):
                names.append(self.tables.cards[k].sheet.name(c))
            var plays = self.plays_for(self.tables.cards[k].name, names)
            if plays != self.tables.cards[k].grid.plays:
                self.tables.cards[k].grid.plays = plays^
                self.tables.cards[k].grid.redraw()

    def know_tables(mut self):
        """Tells the links which columns each table has (the page's own and every table card's): a key link on a column
        its table doesn't have is refused or unlinked, the panel saying why (D-1341)."""
        if self.has_table:
            var cols = List[String]()
            for c in range(self.frame.columns()):
                cols.append(self.frame.name(c))
            _ = self.links.know(self.name, cols)
        for k in range(len(self.tables)):
            var cols = List[String]()
            for c in range(self.tables.cards[k].sheet.columns()):
                cols.append(self.tables.cards[k].sheet.name(c))
            _ = self.links.know(self.tables.cards[k].name, cols)
        know_starter_tables(self.starter, self.links, self.has_table, self.name, self.tables)
        for k in range(len(self.media.cards)):  # (the cards a link may name beside the tables: completions offer their columns, goal 73)
            if self.media.cards[k].kind == OBJ_VIDEO:
                self.links.know_card(self.media.cards[k].title(), ["file", "t", "frame"])
        for k in range(len(self.docs)):
            self.links.know_card(self.docs[k].name, self.docs[k].columns())

    def resolve_links(mut self):
        """A link typed on a video's name joins its analysis' rows (End.table); a folder's name, its fields' table."""
        self.know_tables()
        var at = self.found_sheet_index()
        if self.video.found_path != "" and at >= 0:
            var k = self.card_of(self.video.found_path)
            if k >= 0:
                _ = self.links.resolve(self.media.cards[k].title(), self.tables.cards[at].name)
        for k in range(len(self.docs)):
            _ = self.links.resolve(self.docs[k].name, self.docs[k].fields_name())

    def row_selection(self, k: Int) -> Selection:
        """Table card k's selected row, whole (every column's text), its selected column's value as the selection's."""
        ref c = self.tables.cards[k]
        return picked_row(c.sheet, c.name, c.grid.cur_row, c.grid.cur_col)

    def video_rows(self, k: Int, column: String) -> CardRows:
        """Video card k's analysis rows as mojoui.links reads them (only `column`, t and frame: a selection reads few)."""
        var at = self.found_sheet_index()
        var table = self.found_table if self.found_table != "" else self.name
        var out = CardRows(self.media.cards[k].title(), table, [column, "t", "frame"])
        out.seeks("t", "frame")
        if self.video.found_path != self.media.cards[k].path or at == -2:
            return out^
        if at == -1:
            fill_rows(out, self.frame)
        else:
            fill_rows(out, self.tables.cards[at].sheet)
        return out^

    def video_table(self, k: Int) -> String:
        """The table holding video card k's analysis rows ("" none)."""
        if self.video.found_path != self.media.cards[k].path or self.found_sheet_index() == -2:
            return ""
        return self.found_table if self.found_table != "" else self.name

    def sheet_selection(self) -> Selection:
        """The sheet's own table's selected row, whole, as row_selection reads a card's."""
        return picked_row(self.frame, self.name, self.grid.cur_row, self.grid.cur_col)

    def near_file(self, path: String, table: String) -> String:
        """A path read from a cell: as it is when absolute, else beside the file `table` came from (the sheet's own
        source, or a table card's)."""
        if path.startswith("/") or path == "":
            return self.confined(path)
        var src = self.data_source if self.data_source != "" else self.source
        var t = self.tables.find(table)
        if t >= 0 and self.tables.cards[t].source != "":
            src = self.tables.cards[t].source
        var cut = src.rfind("/").or_else(-1)
        return self.confined((String(src[byte=0:cut + 1]) if cut >= 0 else String("")) + path)

    def confined(self, path: String) -> String:
        """A path read from a cell, or "" on the public copy when it's outside the starter and this visitor's own folders
        (its documents and its uploads: round 6). When a per-share allowlist is set (`has_allowed_paths`), only files
        explicitly listed for this share (plus this visitor's own folders) are allowed."""
        if self.has_allowed_paths:
            return String(path.strip()) if self.path_allowed(path) else String("")
        var own = List[String]()
        own.append(self.documents())
        own.append(self.documents().replace("/documents/", "/uploads/"))
        return path if media_path_ok(path, own) else String("")

    def time_linked_video(self, table: String) -> Int:
        """The video card a log table runs with (a time link between them), else -1."""
        for l in self.links.items:
            if l.kind != LINK_TIME:
                continue
            var other = l.b.card if l.a.card == table else (l.a.card if l.b.card == table else String(""))
            if other == "":
                continue
            for v in range(len(self.media)):
                if self.media.cards[v].kind == OBJ_VIDEO and self.media.cards[v].title() == other:
                    return v
        return -1

    def video_clock(self, table: String) -> Tuple[String, Float64]:
        """The time link a log table runs with its video by (time_linked_video's): the log's column, and the seconds to
        add to it for the video's own time. ("", 0.0) without one."""
        var v = self.time_linked_video(table)
        if v >= 0:
            for l in self.links.items:
                if l.kind == LINK_TIME and l.a.card == table and l.b.card == self.media.cards[v].title():
                    return (l.a.column, l.offset)
                if l.kind == LINK_TIME and l.b.card == table and l.a.card == self.media.cards[v].title():
                    return (l.b.column, -l.offset)
        return (String(""), 0.0)

    def follow_file(mut self, f: Follow, sel: Selection) -> String:
        """A key link onto a video card's `file`: the card (named by the link; made when missing) plays the row's file.
        What it says ("" nothing)."""
        var picked = f.value
        if sel.column != "" and sel.column != "file" and sel.value != f.value and is_video_file(sel.value):  # (another camera's cell, itself picked: that one plays)
            picked = sel.value
        var path = self.near_file(picked, sel.table)
        if play_kind(path, f.card) == PLAY_AUDIO and file_exists(path):  # (♪ cells: no audio player in mojoui yet, so it says so)
            return file_name(path) + " is audio: playing audio isn't built yet"
        var at = -1
        for v in range(len(self.media)):
            if self.media.cards[v].title() == f.card:
                at = v
        var episode = self.watch_episode(f.card, at, path, sel)
        if episode != "":
            return episode
        var span = media_span(path)
        if not is_video_file(path) or not file_exists(span.file):
            if at >= 0 and is_video_file(path):
                var row_id = sel.cells[0] if len(sel.cells) > 0 and sel.cells[0] != "" else file_name(path)
                var gone = self.media.cards[at].path
                self.media.set_empty(
                    at,
                    "Clip not bundled for " + row_id,
                    file_name(span.file) + " isn't on disk here — select another row with an available clip.",
                )
                for j in range(len(self.tracks)):
                    if self.tracks.cards[j].video == gone and gone != "":
                        self.tracks.cards[j].video = ""
                return "no local clip for " + row_id
            return ""
        var id = sel.value_of("episode") if not span.whole() else String("")
        var tall = self.grid_h()
        var said = self.play_in(f.card, path, "episode " + id if id != "" else String(""))
        if said != "" and not span.whole() and not self.story.tour_active:
            if at < 0:
                self.show_watching()
            self.make_room_to_watch(f.card)
            self.keep_row_seen(tall - self.grid_h())
        return said

    def play_in(mut self, card: String, path: String, note: String = "") -> String:
        """The video card called `card` (made when missing) plays the file (`note`: what it says it plays, when not the
        file's name), and the lanes in step with its old one go with it."""
        var at = -1
        for v in range(len(self.media)):
            if self.media.cards[v].title() == card:
                at = v
        var old = self.media.cards[at].path if at >= 0 else String("")
        try:
            var vw = min(MEDIA_W, self.sheet_width() * 2 // 5)  # (a new card: a row of its own, the log's lanes beside it)
            var spot = self.free_place(self.sheet_width(), vw * 9 // 16 + 80)
            var v = self.media.named(card, path, spot[0], spot[1], vw)
            self.media.cards[v].note = note
            if at < 0 and not self.story.tour_active:
                self.reveal = 1 + len(self.objects) + v
                self.reveal_count += 1
            for j in range(len(self.tracks)):  # (a log in step with the old file: in step with the new one)
                if self.tracks.cards[j].video == old and old != "":
                    self.tracks.cards[j].video = path
            if old != path:
                self.sync_lanes()
            if self.media.cards[v].player and old != path:
                self.media.cards[v].player.value().state.play()
            if self.trace:
                print("OPEN: " + card + " " + file_name(path), flush=True)
            return card + " plays " + (note if note != "" else file_name(path))
        except e:
            self.message = "Couldn't open " + file_name(path) + ": " + String(e)
            return ""

    # ---------- a LeRobot episode picked (mojoui.lerobotfleet, robotics round 2, L1) ----------

    def frames_of(self, sel: Selection, episode: Int) -> String:
        """The file an episode's frames are in: the row's data_file, else (an answer's row) the sheet's row for that episode."""
        var f = sel.value_of("data_file")
        if f == "" and episode >= 0:
            var e = EpisodeColumns(self.frame).episode
            var d = self.frame.index("data_file")
            if e >= 0 and d >= 0:
                var n = self.frame.rows()
                if episode < n and Int(self.frame.value(e, episode)) == episode:  # (a dataset lists them in order)
                    f = self.frame.plain_text(d, episode)
                else:
                    for r in range(n):
                        if Int(self.frame.value(e, r)) == episode and not self.frame.is_null(e, r):
                            f = self.frame.plain_text(d, r)
                            break
        return self.confined(f)

    def watch_episode(mut self, card: String, at: Int, path: String, sel: Selection) -> String:
        """A row that is an episode of a packed video, or names one of a dataset's: its part is cut into a small clip off the UI
        thread, its gripper read from its frames' file; both land in take_watched. What it says ("": the row is no such one, or its
        video is a file that plays as it is). A server cuts nothing for a visitor: the part plays where it lies."""
        if self.away():
            return ""
        var span = media_span(path)
        var id = sel.value_of("episode")
        var episode = -1
        try:
            episode = Int(id.replace(",", ""))
        except:
            pass
        var frames = self.frames_of(sel, episode) if episode >= 0 else String("")
        if frames != "" and not file_exists(frames) and not hub_file(frames):
            frames = ""
        var here = is_video_file(path) and file_exists(span.file)
        var far = String("") if here or not is_video_file(path) else clip_source(path)  # (a dataset opened by its link: the same part, at the Hub)
        var part = path if here and not span.whole() else far
        if part == "" and frames == "":
            if episode < 0 or not self.is_dataset():
                return ""
            self.stop_watching()  # (an episode with nothing of it here: the last one's gripper doesn't stay under its name)
            var last = self.tracks.find(GRIPPER_CARD)
            if last >= 0:
                self.tracks.remove(last)
            if here:
                return ""
            if at >= 0:
                self.media.set_empty(at, "No video of episode " + id + " here", file_name(span.file) + " isn't on this machine, and neither are the episode's frames.")
            return "episode " + id + " (neither its video nor its frames are on this machine)"
        self.stop_watching()
        self.watch_card = card
        self.watching = watch_job(part, frames, episode)
        var g = self.tracks.find(GRIPPER_CARD)
        if g >= 0:  # (never the last row's line under this row's name)
            self.tracks.cards[g].note = "opening episode " + id
        if part != "":
            if at >= 0 and kept_clip(part) == "":
                self.media.set_empty(at, "Opening episode " + id + "…", "Its part of " + file_name(span.file) + (" is coming from Hugging Face" if far != "" else " is being cut into a clip"))
            return "episode " + id
        if here:
            return ""  # (a file of its own: it plays as it is, the gripper follows)
        if at >= 0:
            self.media.set_empty(at, "No video of episode " + id + " here", file_name(span.file) + " isn't on this machine: the dataset's tables are, its videos aren't.")
        return "episode " + id + " (its video isn't on this machine)"

    def stop_watching(mut self):
        if self.watching:
            var job = self.watching.take()
            job.cancel()
            _ = job.wait()  # (ffmpeg stops within milliseconds)

    def show_watching(mut self):
        """The first episode picked: its panel opens; one a person closed stays closed."""
        if not self.sidecar.is_open() and not self.sidecar.user_closed:
            self.sidecar.dock = DOCK_BOTTOM  # (under the table: the questions keep the page's side)
        self.sidecar_auto_open(SC_VIDEO)

    def make_room_to_watch(mut self, card: String):
        """An episode plays in the Sidecar under the table: it grows to about half the window, unless a person sized it."""
        if self.sidecar_bottom_active() and self.sidecar.make_room(self.win_w, self.win_h) and self.trace:
            print("SIDECAR: " + String(self.sidecar.height) + " tall for " + card, flush=True)

    def take_watched(mut self):
        """The picked episode's clip and gripper, once they're there."""
        if not self.watching or self.watching.value().poll() == JOB_RUNNING:
            return
        var job = self.watching.take()
        self.version += 1
        try:
            var w = job.result()
            var tall = self.grid_h()
            var cards = len(self.media) + len(self.tracks)
            if w.clip != "":
                var card = String(self.watch_card)
                var said = self.play_in(card, w.clip, "episode " + String(w.episode) if w.episode >= 0 else String(""))
                if said != "":
                    self.message = self.watch_card + " plays episode " + String(w.episode) if w.episode >= 0 else said
                if w.problem != "" and self.trace:
                    print("WATCH: not cut, playing it where it lies: " + w.problem, flush=True)
            elif w.problem != "":  # (from the Hub: nothing here to play instead)
                self.message = "Couldn't fetch episode " + String(w.episode) + "'s video: " + w.problem
                for k in range(len(self.media)):
                    if self.media.cards[k].title() == self.watch_card:
                        self.media.set_empty(k, "Couldn't fetch episode " + String(w.episode) + "'s video", w.problem)
                if self.trace:
                    print("WATCH: no clip: " + w.problem, flush=True)
            var g = self.tracks.find(GRIPPER_CARD)
            if len(w.series.names) > 0 and w.series.rows() > 0:
                var v = -1
                for k in range(len(self.media)):
                    if self.media.cards[k].title() == self.watch_card and self.media.cards[k].path != "":
                        v = k
                var spot = self.lanes_place(v)
                g = self.tracks.add(GRIPPER_CARD, w.series.copy(), self.media.cards[v].path if v >= 0 else String(""), spot[0], spot[1], spot[2], spot[3])
                self.tracks.cards[g].note = "episode " + String(w.episode) + (" · in step with " + self.watch_card if v >= 0 else String(""))
            elif g >= 0:
                self.tracks.remove(g)
            if len(self.media) + len(self.tracks) > cards:
                self.show_watching()
            if w.clip != "":
                self.make_room_to_watch(String(self.watch_card))
            self.keep_row_seen(tall - self.grid_h())
            if w.series_problem != "":
                self.message = "Couldn't read episode " + String(w.episode) + "'s frames: " + w.series_problem
            if self.trace:
                print("WATCH: episode " + String(w.episode) + " " + (file_name(w.clip) if w.clip != "" else String("no video")) + " in " + fixed(w.clip_ms, 1) + " ms; gripper "
                      + String(w.series.rows()) + " frames, " + String(len(w.series.names)) + " channels in " + fixed(w.series_ms, 1) + " ms", flush=True)
        except e:
            self.message = "Couldn't open the episode: " + String(e)

    def keep_row_seen(mut self, lost: Int):
        """The table just became `lost` points shorter (the Sidecar opened or grew under it): the picked row stays in sight."""
        if lost <= 0:
            return
        var k = self.shown_card()
        if k >= 0:
            ref t = self.tables.cards[k]
            if t.grid.cur_row >= 0:
                var was = t.grid.size
                t.grid.size = (was[0], max(was[1] - Float64(lost), 60.0))  # (for the scroll alone: the next paint says the real size)
                t.grid.reveal_cell(t.grid.cur_row, max(t.grid.cur_col, 0), t.sheet)
                t.grid.size = was
        elif self.grid.cur_row >= 0:
            var was = self.grid.size
            self.grid.size = (was[0], max(was[1] - Float64(lost), 60.0))
            self.grid.reveal_cell(self.grid.cur_row, max(self.grid.cur_col, 0), self.frame)
            self.grid.size = was

    def lanes_place(mut self, v: Int) -> Tuple[Int, Int, Int, Int]:
        """Where a log's new lanes go (x, y, w, h): beside video card v, in the space left of the page; without one, a free place."""
        if v < 0:
            var spot = self.free_place(720, TRACK_H * 2)
            return (spot[0], spot[1], 720, TRACK_H * 2)
        ref c = self.media.cards[v]
        var x = c.x + c.w + 16
        return (x, c.y, max(self.sheet_width() - x, 480), max(c.h, TRACK_H))

    def follow_log(mut self, f: Follow) -> String:
        """A key link onto a log table (a time column; many recordings, one key each): the rows with the selection's key
        become its card's lanes (mojoui.trackcard.series_where), in step with the video the log is time-linked to; a
        table of (channel, limit) rows adds its spec lines. What it says ("" not a log)."""
        if f.kind != LINK_KEY:  # (a moment, not a key: select_at_time follows it; slicing by "t" = "" would empty the span)
            return ""
        var t = self.tables.find(f.table)
        if t < 0 or time_column(self.tables.cards[t].sheet) < 0 or self.tables.cards[t].sheet.index(f.column) < 0:
            return ""
        if self.time_linked_video(f.table) < 0:  # (only a log that runs with a video card's clock is sliced: an explicit time link)
            self.tables.cards[t].clear_span()  # (and a run picked meanwhile must not leave the last run's rows behind)
            return ""
        self.tables.cards[t].follow_span(f.column, f.value, 0, 0)  # (until this key's rows are found: its row follows nothing, never the last run's)
        var t0 = now_ns()
        ref sheet = self.tables.cards[t].sheet
        var ready = (Bool(self.log_index) and self.log_index_table == f.table and self.log_index.value().column == f.column and self.log_index.value().rows == sheet.rows()
                     and self.log_index.value().edits == sheet.edits())
        if not ready and sheet.rows() > SCAN_MOST:  # (a long log: its key index is built off the UI thread first; the slice follows)
            self.pending_slice = f
            if not self.log_index_job:
                self.log_index_job = start_ui_job(KeyIndexJob(sheet.snapshot(), f.column))
                self.log_index_table = f.table
                self.log_index = None
                if self.trace:
                    print("JOB: start index " + f.table + "." + f.column + " (" + grouped(sheet.rows()) + " rows)", flush=True)
            return "indexing " + f.table + " by " + f.column + "…"
        try:
            var clock = self.video_clock(f.table)  # (the lanes on the video's own time: its playhead is their cursor)
            var got = series_where_indexed(sheet, f.column, f.value, self.log_index.value(), clock[0], clock[1]) if ready else series_where(sheet, f.column, f.value, clock[0], clock[1])
            var ts = got[0].copy()
            if ts.rows() == 0:
                return ""
            var span = key_rows(sheet, f.column, f.value, self.log_index.value()) if ready else self.tables.cards[t].span_where(f.column, f.value)
            self.tables.cards[t].follow_span(f.column, f.value, span[0], span[1])  # (the raw log's row follows the video inside this run)
            var v = self.time_linked_video(f.table)
            var video = self.media.cards[v].path if v >= 0 else String("")
            var name = f.table
            var k = self.tracks.find(name)
            if k < 0:
                var spot = self.lanes_place(v)
                k = self.tracks.add(name, ts^, video, spot[0], spot[1], spot[2], spot[3])
            else:
                k = self.tracks.add(name, ts^, video, 0, 0, 0, 0)
            ref card = self.tracks.cards[k]
            card.mark(got[1].copy())
            for j in range(len(self.tables)):  # (a spec table: its first column names channels, its second holds limits)
                ref sp = self.tables.cards[j].sheet
                if j == t or sp.columns() < 2 or sp.rows() > 200 or sp.kind(0) != TEXT:
                    continue
                var names = List[String]()
                var values = List[Float64]()
                for r in range(sp.rows()):
                    try:
                        values.append(Float64(sp.plain_text(1, r).replace(",", "")))
                        names.append(sp.plain_text(0, r))
                    except:
                        pass
                _ = card.limits(names, values)
            card.note = f.value + " · in step with " + (self.media.cards[v].title() if v >= 0 else String("no video"))
            if self.trace:
                print("SLICE: " + f.table + " " + f.column + "=" + f.value + " " + String(card.series.rows()) + " rows, "
                      + String(len(card.series.names)) + " channels, " + fixed(Float64(now_ns() - t0) / 1e6, 1) + " ms", flush=True)
            return f.table + " · " + f.value + " (" + String(card.series.rows()) + " rows)"
        except e:
            self.message = "Couldn't slice " + f.table + ": " + String(e)
            return ""

    def picked_video(self) -> Bool:
        """The sheet's picked cell names a video itself (one of an episode's cameras): picking it is a pick, in the same row too."""
        var c = self.grid.cur_col
        var r = self.grid.cur_row
        return 0 <= c < self.frame.columns() and 0 <= r < self.frame.rows() and self.frame.kind(c) == TEXT and is_video_file(self.frame.plain_text(c, r))

    def follow_sheet_row(mut self):
        """The sheet's picked row, followed through its links (as a tap on it is)."""
        if self.grid.cur_row >= 0 and len(self.links.for_card(self.name)) > 0:
            self.followed_row = self.grid.cur_row
            self.followed_links = self.links.changed
            self.follow_selection(self.sheet_selection(), -1)

    def follow_row(mut self, k: Int):
        """Table card k's selected row, followed through the sheet's links."""
        self.follow_selection(self.row_selection(k), k)

    def follow_selection(mut self, sel: Selection, k: Int):
        """A selected row (table card k's; -1: the sheet's own), followed through the sheet's links (mojoui.links): linked
        videos seek to its first sighting or play its file, logs show its slice, folders of documents show its document
        with the chosen field marked, linked tables select its rows."""
        if sel.row < 0:
            return
        self.story_follow(sel)
        var follows = self.links.follow(sel)
        var clips = self.media.video_paths()
        _ = self.poll_media()  # (a probe that landed since: the player knows its length before it seeks)
        if self.trace:
            var cells = String("")
            for i in range(min(len(sel.names), 4)):
                cells += (" " if i > 0 else "") + sel.names[i] + "=" + sel.cells[i]
            print("SELECT: " + sel.card + " row " + String(sel.row + 1) + " " + cells + " · " + String(len(follows)) + " linked", flush=True)
        var said = List[String]()
        for ref l in self.links.items:  # (a row with no file for a linked video card: the card goes, rather than show another row's)
            if l.kind != LINK_KEY or not (l.a.column == "file" or l.b.column == "file"):
                continue
            var mine = l.a if l.b.column == "file" else l.b
            var card = l.b.card if l.b.column == "file" else l.a.card
            if (mine.card == sel.card or mine.table_name() == sel.table) and sel.value_of(mine.column) == "":
                for v in range(len(self.media)):
                    if self.media.cards[v].title() == card:
                        var row_id = sel.cells[0] if len(sel.cells) > 0 and sel.cells[0] != "" else String("this row")
                        var gone = self.media.cards[v].path
                        self.media.set_empty(
                            v,
                            "No video clip for " + row_id,
                            "Select a row with a video file in the " + mine.column + " column to play it here.",
                        )
                        for j in range(len(self.tracks)):
                            if self.tracks.cards[j].video == gone and gone != "":
                                self.tracks.cards[j].video = ""
                        said.append("no video for " + row_id)
                        break
        var handled = List[Bool]()
        for ref f in follows:  # (files first: a log's slice then runs with the video it opened)
            var h = False
            if f.column == "file":
                var w = self.follow_file(f, sel)
                if w != "":
                    said.append(w)
                    h = True
            handled.append(h)
        var fi = 0
        for ref f in follows:
            fi += 1
            if handled[fi - 1]:
                continue
            var lw = self.follow_log(f)
            if lw != "":
                said.append(lw)
                continue
            var done = False
            for v in range(len(self.media)):  # a video whose rows the link reaches: it seeks
                if self.media.cards[v].kind != OBJ_VIDEO or not self.media.cards[v].player:
                    continue
                var vt = self.video_table(v)
                if not (self.media.cards[v].title() == f.card or (vt != "" and vt == f.table)):
                    continue
                var r = self.video_rows(v, f.column).react(f)
                var length = self.media.cards[v].player.value().state.duration
                if r.action == REACT_SEEK and r.time >= 0 and r.time < 1e299 and (length <= 0 or r.time <= length + 1.0):  # (another run's moment: not this camera's)
                    var at = r.time
                    var fps = self.media.cards[v].player.value().state.fps
                    if r.frame >= 0 and fps > 0:  # (the row's own frame, not its time rounded to text: mid-frame, so it lands on it)
                        at = (Float64(r.frame) + 0.5) / fps
                    elif fps > 0:  # round truncated decimal timestamps (e.g. 0.13333 at 15 fps) to nearest frame
                        at = r.time + 0.5 / fps
                    self.media.cards[v].player.value().seek(at)
                    said.append(self.media.cards[v].title() + " at " + fixed(r.time, 2) + " s")
                if self.trace:
                    print(r.line(), flush=True)
                done = True
            for d in range(len(self.docs)):  # a folder whose fields the link reaches: its document, the field marked
                if self.docs[d].fields_name() != f.table and self.docs[d].name != f.card:
                    continue
                var r = self.docs[d].react(f)
                if self.trace:
                    print(r.line().replace("FOLLOW: " + self.docs[d].name, "FOLLOW: " + self.docs[d].name + " " + self.docs[d].file()), flush=True)
                    if r.action == REACT_HIGHLIGHT:
                        print("DOCUMENT: " + self.docs[d].name + " " + self.docs[d].file() + " field=" + self.docs[d].focus_name() + " page=" + String(r.page)
                              + " x=" + fixed(r.x, 3) + " y=" + fixed(r.y, 3) + " w=" + fixed(r.w, 3) + " h=" + fixed(r.h, 3), flush=True)
                if r.action == REACT_HIGHLIGHT:
                    said.append(self.docs[d].file() + " · " + self.docs[d].focus_name())
                self.doc_feeds[d].poll(self.docs[d])
                done = True
            if done:
                continue
            var t = self.tables.find(f.table)  # a table card the link reaches: its rows are selected
            if t >= 0 and t != k and f.kind == LINK_TIME:
                var r0 = self.tables.cards[t].select_at_time(f.column, f.time)
                if r0 >= 0:
                    said.append(self.tables.cards[t].name + " row " + String(r0 + 1))
                continue
            if t >= 0 and t != k:
                ref c = self.tables.cards[t]
                var col = c.sheet.index(f.column)
                if col >= 0 and c.sheet.rows() <= 100_000:  # (a bigger table isn't copied into text on the UI thread)
                    var rows = CardRows(c.name, c.name, [f.column])
                    fill_rows(rows, c.sheet)
                    var r = rows.react(f)
                    if r.action == REACT_SELECT and len(r.rows) > 0:
                        c.grid.select(r.rows[0], col)
                        c.grid.reveal_cell(r.rows[0], col, c.sheet)
                        said.append(c.name + " row " + String(r.rows[0] + 1))
                    if self.trace:
                        print(r.line(), flush=True)
        if k >= 0 and self.media.video_paths() != clips:  # (a card's row changed the clip: the sheet's row isn't the one followed any more)
            self.followed_row = -1
        if len(said) > 0:
            self.message = sel.card + " row " + String(sel.row + 1) + " → " + "; ".join(said)
        self.version += 1

    def pack_rows(mut self, k: Int):
        """Export pack: per row of table card k, a PDF (the row; what its links reach: the linked tables' rows, the video's
        frame with the thing marked, the document's page with the field marked) and a clip of the video around it (faces
        blurred, the row's key burned in), written by one job to <documents>/pack/<key>.pdf and .mp4."""
        if self.packing:
            self.message = "A pack is being written already"
            return
        ref c = self.tables.cards[k]
        if c.sheet.rows() == 0 or c.sheet.columns() == 0:
            self.message = "Nothing to pack: " + c.name + " has no rows"
            return
        var folder = self.documents() + "/" + PACK_DIR
        make_dir(folder)
        var most = PUBLIC_PACK_ROWS if self.public else c.sheet.rows()  # (the public copy: a pack is a download, kept small)
        var job = PackJob(self.video.found)
        var keep = c.grid.cur_row
        var keep_col = c.grid.cur_col
        var key_name = c.sheet.name(0)
        var n = 0
        for row in range(c.sheet.rows()):
            if not c.sheet.alive(row):
                continue
            if n >= most:
                self.message = "The web copy packs the first " + String(most) + " rows: ask for fewer to pack them all"
                break
            var key = c.sheet.display(0, row)
            var title = capital(key_name.replace("_", " ")) + " " + key
            var p = Pack(title, c.name + (" · " + self.query_ask if self.query_ask != "" else String("")), "omxplorer · " + self.sheet_name + " · " + c.name + " row " + String(row + 1))
            p.colour(hex_of(self.pal.accent))
            var facts = List[Tuple[String, String]]()
            for col in range(min(c.sheet.columns(), 6)):
                facts.append((c.sheet.name(col), c.sheet.display(col, row)))
            c.grid.select(row, 0)
            var sel = self.row_selection(k)
            var follows = self.links.follow(sel)
            var frame_t = -1.0
            var frame_video = String("")
            var frame_boxes = List[Box]()
            var frame_no = -1
            var doc_path = String("")
            var doc_page = 0
            var doc_boxes = List[Box]()
            var doc_caption = String("")
            var tables = List[Tuple[String, List[String], List[String]]]()
            var log_said = String("")
            for ref f in follows:
                if f.column == "file" and frame_t < 0:  # (a row's own clip: the frame at its log's last release)
                    var path = self.near_file(f.value, sel.table)
                    if is_video_file(path) and file_exists(media_span(path).file):
                        var at_t = 0.0
                        var marked = False
                        var dur = 0.0
                        for ref g in follows:
                            var t = self.tables.find(g.table)
                            if t < 0 or g.column == "file" or time_column(self.tables.cards[t].sheet) < 0 or self.time_linked_video(g.table) < 0:
                                continue
                            if not self.log_index or self.log_index_table != g.table:
                                continue  # (the log's index is built by its first slice: without it no row is read here)
                            try:  # (cheap per row: the time and event cells of its rows, then one row's numbers)
                                var clock = self.video_clock(g.table)  # (on the video's own time, as its slice on the page is)
                                var m = last_off_mark(self.tables.cards[t].sheet, g.column, g.value, self.log_index.value(), clock[0], clock[1])
                                marked = m[1] >= 0
                                at_t = max(m[0], 0.0)  # (an event before the video starts: its first frame)
                                dur = m[2]
                                if m[1] >= 0:
                                    log_said = g.table + " at " + clock_text(at_t) + ": " + row_words(self.tables.cards[t].sheet, m[1])
                            except:
                                pass
                        frame_video = path
                        frame_t = at_t if marked else max(dur, 0.0) / 2
                        frame_no = -1
                for v in range(len(self.media)):
                    var vt = self.video_table(v)
                    if self.media.cards[v].kind != OBJ_VIDEO or self.media.cards[v].path == "" or not (self.media.cards[v].title() == f.card or (vt != "" and vt == f.table)):
                        continue
                    var r = self.video_rows(v, f.column).react(f)
                    if r.action == REACT_SEEK and r.time < 1e299 and frame_t < 0:
                        frame_t = r.time
                        frame_no = r.frame
                        frame_video = self.media.cards[v].path
                        for b in self.boxes_at(f.column, f.value, r.frame):
                            frame_boxes.append(b)
                for d in range(len(self.docs)):
                    if self.docs[d].fields_name() != f.table and self.docs[d].name != f.card:
                        continue
                    var rows = self.docs[d].card_rows()
                    var r = rows.react(f)
                    if r.action == REACT_HIGHLIGHT and len(r.rows) > 0 and doc_path == "":
                        doc_path = self.docs[d].files[r.rows[0]]
                        doc_page = r.page
                        doc_boxes.append(Box(r.x, r.y, r.w, r.h))
                        var lbl = self.docs[d].labels[self.docs[d].focus].label if 0 <= self.docs[d].focus < len(self.docs[d].labels) else String("")
                        var val = self.docs[d].fields[r.rows[0]][self.docs[d].focus].value if r.rows[0] < len(self.docs[d].fields) and self.docs[d].focus < len(self.docs[d].fields[r.rows[0]]) else String("")
                        doc_caption = file_name(doc_path) + ", page " + String(r.page + 1) + ": " + lbl + " reads “" + val + "”"
                        facts.append((lbl + " (" + file_name(doc_path) + ")", val if val != "" else String("—")))
                var t = self.tables.find(f.table)
                if t >= 0 and t != k:
                    ref tc = self.tables.cards[t]
                    if tc.sheet.rows() <= 100_000 and tc.sheet.index(f.column) >= 0:
                        var cr = CardRows(tc.name, tc.name, [f.column])
                        fill_rows(cr, tc.sheet)
                        var r = cr.react(f)
                        if r.action == REACT_SELECT and len(r.rows) > 0 and tc.sheet.columns() <= 12 and self.video_table_index() != t:
                            var cols = List[String]()
                            var vals = List[String]()
                            for col in range(tc.sheet.columns()):
                                cols.append(tc.sheet.name(col))
                                vals.append(tc.sheet.display(col, r.rows[0]))
                            tables.append((tc.name, cols^, vals^))
            if frame_t >= 0:
                facts.append(("Seen on camera", clock_text(frame_t) + (" · frame " + String(frame_no) if frame_no >= 0 else String(""))))
            p.page("Evidence")
            p.facts(facts)
            if frame_t >= 0:
                p.video_frame(frame_video, frame_t, frame_boxes, file_name(frame_video) + " at " + clock_text(frame_t) + (" (frame " + String(frame_no) + "): the first frame it is seen" if frame_no >= 0 else String(": the moment its log marks last")))
            if log_said != "":
                p.text(log_said)
            for ref tb in tables:
                var rows = List[List[String]]()
                rows.append(tb[2].copy())
                p.table(tb[1], rows, tb[0])
            if doc_path != "":
                p.page("Document")
                p.pdf_page(doc_path, doc_page, doc_boxes, doc_caption)
            else:
                p.page("Document")
                p.text("No document is linked to this row.")
            var named = export_path(folder, key, "", "row-" + String(row + 1))  # (a cell's words, made a safe name inside the pack: round 6)
            job.add(p^, named + ".pdf")
            if frame_t >= 0:
                job.clip(Clip(frame_video, named + ".mp4", max(frame_t - 1.5, 0.0), frame_t + 4.5, title + " · {t}", frame_no >= 0))  # (blur: the analysis' face rows; a row's own clip has none)
            n += 1
        if keep >= 0:
            c.grid.select(keep, keep_col)
        var card_name = c.name
        self.packing = start_ui_job(job^)
        self.pack_card = card_name
        self.say(Activity.running("Packing " + card_name, 0.0, String(n) + " rows · a PDF and a clip each"))
        if self.trace:
            print("JOB: start pack " + card_name + " " + String(n) + " rows", flush=True)
        self.version += 1

    def video_table_index(self) -> Int:
        return self.found_sheet_index()

    def boxes_at(self, column: String, value: String, frame: Int) -> List[Box]:
        """The analysis rows' boxes on `frame` whose `column` holds `value` (the thing a pack marks on its frame)."""
        var out = List[Box]()
        var at = self.found_sheet_index()
        if at == -2 or frame < 0:
            return out^
        var cols: List[String] = [column, "frame", "x", "y", "w", "h"]
        var rows = CardRows("", "", cols)
        if at == -1:
            fill_rows(rows, self.frame)
        else:
            fill_rows(rows, self.tables.cards[at].sheet)
        for r in range(rows.rows()):
            if rows.cell(r, 0) == value and rows.cell(r, 1) == String(frame):
                try:
                    out.append(Box(atof(rows.cell(r, 2)), atof(rows.cell(r, 3)), atof(rows.cell(r, 4)), atof(rows.cell(r, 5))))
                except:
                    pass
        return out^

    def poll_pack(mut self):
        if not self.packing or self.packing.value().poll() == JOB_RUNNING:
            if self.packing:
                var p = self.packing.value().progress()
                var share = Float64(p.done) / Float64(p.total) if p.total > 0 else 0.0
                self.island.progress(min(share, 1.0), String(Int(share * 100)) + "% · packing", self.font, now_ns())
            return
        var job = self.packing.take()
        try:
            var r = job.result()
            self.message = "Packed " + self.pack_card + ": " + String(len(r.pdfs)) + " PDFs and " + String(len(r.clips)) + (" clips, downloading as one file" if self.public else " clips in your documents (" + PACK_DIR + ")")
            self.hand_over(self.documents() + "/" + PACK_DIR)
            self.say(Activity.done("Packed " + self.pack_card, String(len(r.pdfs)) + " PDFs · " + String(len(r.clips)) + " clips · " + fixed(r.milliseconds / 1000.0, 1) + " s"))
            if self.trace:
                print("JOB: landed pack " + self.pack_card + " " + String(len(r.pdfs)) + " pdfs " + String(len(r.clips)) + " clips " + fixed(r.milliseconds, 1) + " ms", flush=True)
                for f in r.pdfs:
                    print("PACK: " + f, flush=True)
                for f in r.clips:
                    print("PACK: " + f, flush=True)
        except e:
            self.message = "Couldn't write the pack: " + String(e)
            self.say(Activity.error("Couldn't write the pack", String(e)))
        self.version += 1

    def open_editor(mut self, k: Int):
        """Card k's video in the editor (mojoui.mediatimeline), over the whole window: the analysis' rows as lanes (when
        this video was analyzed), its log's columns as lines, the sentence bar. Done comes back to the sheet."""
        if k < 0 or k >= len(self.media) or not self.media.cards[k].player:
            return
        var path = self.media.cards[k].path
        if not self.media.cards[k].player.value().ready():
            self.message = file_name(path) + " is still opening"
            self.version += 1
            return
        try:
            var tk = self.tracks.for_video(path)
            var log = Optional[TimeSeries](self.tracks.cards[tk].series.copy()) if tk >= 0 else Optional[TimeSeries](None)
            var was = self.video.busy()
            var t = self.media.cards[k].player.value().state.t()
            var ed = MediaTimeline.open_with(self.media.cards[k].player.value().info, EDITOR_MSG, EDITOR_CANVAS, at=t, log=log.copy(),
                                             room_w=self.win_w - 40, room_h=self.win_h - 32)  # (the card's probe: nothing waits)
            self.video.prepare_editor(ed, self.media, k, log^)  # (mojoui.videocard: its rows as lanes, or its analysis started)
            if not was and self.video.analyzing:
                self.analysis_started(k)
            self.editor = ed^
            self.feed.poll(self.editor.value())
            if self.trace:
                print("EDITOR: open " + file_name(path), flush=True)
        except e:
            self.say(Activity.error("Couldn't open the editor", String(e)))
        self.version += 1

    def start_analysis(mut self, k: Int, which: Int):
        """Analyzer `which` over card k's video, as a background job (mojoui.videocard): the card shows how far it is, the
        island too."""
        var log = Optional[TimeSeries](None)
        var tk = self.tracks.for_video(self.media.cards[k].path)
        if tk >= 0:
            log = self.tracks.cards[tk].series.copy()
        if not self.video.analyze(self.media, k, which, log^):
            self.message = self.video.problem
            if analyzer_needs_log(which) and tk < 0:
                self.say(Activity.error("No log for " + file_name(self.media.cards[k].path), "insert its CSV (t, lat, lon) first"))
            self.video.problem = ""
            return
        self.analysis_started(k)

    def analysis_started(mut self, k: Int):
        var which = self.video.analyzing_which
        if self.trace:
            print("JOB: start analyze " + file_name(self.media.cards[k].path) + " with " + analyzer_names()[which])
        self.say(Activity.running("Analyzing " + file_name(self.media.cards[k].path), 0.0, analyzer_names()[which]))

    def analysis_landed(mut self, var a: Analyzed):
        """The rows land as a table: the sheet's own when it's still the blank one the video opened with (beside the
        card, as tall as it), else a table card beside the video. The video's player marks what was found."""
        var path = self.video.analyzing_path
        var rows_name = analyzer_rows(a.analyzer, path)
        var name = rows_name if rows_name != analyzer_rows(a.analyzer) else file_name(path) + " · " + rows_name  # (a name with the video's in it stands alone)
        var rows = self.video.found.rows()  # (VideoWork kept the rows and marked the card's player)
        var secs = a.milliseconds / 1000.0
        var k = self.card_of(path)
        var blank = self.source == "blank" and self.frame.edits() == 0 and len(self.objects) == 0 and len(self.tiles) == 0
        try:
            if blank:
                self.adopt_table(a.take_sheet())
                self.source = path
                self.data_source = ""
                self.doc_path = ""
                self.ref_only_source = ""
                self.name = rows_name
                if a.analyzer == INSPECTION:
                    self.mark_track(path, place_marks(self.frame))
                self.table_title = name
                self.found_table = ""
            else:
                var x = 0
                var y = 0
                var w = 640
                var h = 400
                if k >= 0:
                    ref c = self.media.cards[k]
                    x = c.x + c.w + 16
                    y = c.y
                    w = max(self.sheet_width() - x, 480)
                    h = c.h
                var t = self.tables.add(name, a.take_sheet(), x, y, w, h, self.font, self.pal)
                var said = analyzer_names()[a.analyzer]
                var paren = said.find(" (").or_else(-1)
                self.tables.cards[t].note = String(said[byte=:paren]) if paren > 0 else said  # (the analyzer, short: one line in the title bar)
                if a.analyzer == INSPECTION:
                    self.mark_track(path, place_marks(self.tables.cards[t].sheet))
                self.found_table = name
                self.reveal_table(t)
        except e:
            self.say(Activity.error("Couldn't show the rows", String(e)))
            self.version += 1
            return
        if self.editor:  # (the editor waiting on these rows: its lanes and chips)
            self.video.feed_editor(self.editor.value())
            self.feed.poll(self.editor.value())
        self.timed(a.milliseconds)
        if self.trace:
            print("JOB: landed analyze " + file_name(path) + " " + String(rows) + " rows " + fixed(a.milliseconds, 1) + " ms")
        self.message = name + ": " + grouped(rows) + " rows from " + grouped(self.video.found.frames) + " frames in " + fixed(secs, 1) + " s (classic GPU vision; a model plugs in later)"
        self.say(Activity.done(name, grouped(rows) + " rows · " + fixed(secs, 1) + " s"))
        self.version += 1

    def adopt_table(mut self, var sheet: Sheet):
        """A new table for the sheet's own, keeping what's on the sheet around it (the video card it came from)."""
        self.use_table(sheet^)
        self.seen_edits = self.frame.edits()
        self.grid = DataGrid()
        self.grid.prepare(self.frame, self.font, self.pal)
        for c in range(self.frame.stored()):
            if self.frame.kind(c) == TEXT:
                self.grid.fit(c, self.frame, self.font, self.pal)
        var nums = self.numbers()
        self.report_col = nums[0] if len(nums) > 0 else 0
        self.grid.select(0, 0)
        self.select_cell(0, 0)
        self.refresh()

    def found_sheet_index(self) -> Int:
        """Where the analysis' rows are: -1 the sheet's own table, a table card's index, or -2 nowhere (closed)."""
        if self.video.found_path == "":
            return -2
        if self.found_table == "":
            return -1 if self.source == self.video.found_path else -2
        var k = self.tables.find(self.found_table)
        return k if k >= 0 else -2

    def reel_flags(self) -> List[Int]:
        """The analysis table's columns a reel can keep frames by (its true/false columns)."""
        var at = self.found_sheet_index()
        if at == -1:
            return flag_columns(self.frame)
        if at >= 0:
            return flag_columns(self.tables.cards[at].sheet)
        return List[Int]()

    def open_reel(mut self, k: Int):
        """The Make a reel dialog for card k: its choices worked out once (captions: a text column of another table that
        names the codes the video read, found by its values)."""
        self.reel_card = k
        self.reel_flag = 0
        self.reel_caption = 0
        self.reel_captions = List[Tuple[String, Int, Int, Int]]()
        self.reel_captions.append(("None", -2, -1, -1))
        if self.video.found_path == self.media.cards[k].path:
            var codes = codes_of(self.video.found)
            var found_at = self.found_sheet_index()
            for t in range(len(self.tables)):
                if t == found_at:
                    continue
                ref sh = self.tables.cards[t].sheet
                for v in range(sh.columns()):
                    if sh.kind(v) != TEXT:
                        continue
                    var key = matching_column(sh, codes, v)
                    if key[0] >= 0 and key[1] > 0:
                        self.reel_captions.append((self.tables.sql_name_of(t) + " · " + sh.name(v), t, key[0], v))
            if found_at != -1 and self.has_table:  # (the sheet's own table can name them too)
                for v in range(self.frame.stored()):
                    if self.frame.kind(v) == TEXT:
                        var key = matching_column(self.frame, codes, v)
                        if key[0] >= 0 and key[1] > 0:
                            self.reel_captions.append((sql_name(self.name) + " · " + self.frame.name(v), -1, key[0], v))
            if len(self.reel_captions) > 1:
                self.reel_caption = 1  # (a caption when there's one to burn: the reel says whose pallet it is)

    def start_reel(mut self):
        """The reel as a background job: the frames where the chosen flag is true, cut from the card's video, faces
        blurred (when asked), the chosen column burned in; <documents>/<video>-reel.mp4, shown as a new card when done."""
        var k = self.reel_card
        if k < 0 or k >= len(self.media) or self.video.reeling:
            return
        var path = self.media.cards[k].path
        var flags = self.reel_flags()
        if self.video.found_path != path or len(flags) == 0:
            self.message = "Analyze " + file_name(path) + " first: a reel keeps the frames where a column of its rows is true"
            self.version += 1
            return
        var flag = flags[min(self.reel_flag, len(flags) - 1)]
        var at = self.found_sheet_index()
        var captions = List[Caption]()
        if 0 < self.reel_caption < len(self.reel_captions):
            var ch = self.reel_captions[self.reel_caption]
            var names = lookup(self.frame, ch[2], ch[3]) if ch[1] == -1 else lookup(self.tables.cards[ch[1]].sheet, ch[2], ch[3])
            var flag_name = self.frame.name(flag) if at == -1 else self.tables.cards[at].sheet.name(flag)
            captions = flagged_captions(self.video.found, self.video.flagged_kind(), names, flag_name)
        var out = self.documents() + "/" + file_stem(path) + "-reel.mp4"
        var started = self.video.reel(self.media, k, self.frame, flag, captions, self.reel_blur, out) if at == -1 else self.video.reel(self.media, k, self.tables.cards[at].sheet, flag, captions, self.reel_blur, out)
        if not started:  # (mojoui.videocard says why: no frame has the flag, one runs already)
            self.message = self.video.problem
            self.video.problem = ""
            self.version += 1
            return
        self.reel_card = -1
        if self.trace:
            print("JOB: start reel " + file_name(out))
        self.say(Activity.running("Making " + file_name(out), 0.0, "in the background"))
        self.version += 1

    def reel_landed(mut self, var r: Reel):
        self.timed(r.milliseconds)
        if self.trace:
            print("JOB: landed reel " + file_name(r.path) + " " + String(r.frames) + " frames " + fixed(r.milliseconds, 1) + " ms")
        self.open_media(r.path, 560)  # (a reel sits beside what it came from, a little smaller than its source)
        self.message = "Made " + file_name(r.path) + " · " + fixed(r.seconds, 1) + " s from " + file_name(self.video.reeling_path) + " (in your documents)"
        self.say(Activity.done(file_name(r.path), fixed(r.seconds, 1) + " s reel · " + fixed(r.milliseconds / 1000.0, 1) + " s"))
        self.version += 1

    def question_failed(mut self, said: String):
        """The question asked last failed (`said`: why). The card with its name keeps the answer before, and says so."""
        self.query_said = said
        self.qb.record_error(said)
        self.tables.keeps_old(self.asked_name())

    def asked_name(self) -> String:
        """The card a question's answer lands in: the query's name."""
        var called = String(self.query_name.strip())
        return called if called != "" else String("Query 1")

    def run_query(mut self):
        """The Query dialog's SQL over the sheet's tables (its own and every card's), as a
        job: the answer lands as a table card named as asked (run again under the same name: the same card)."""
        var called = self.asked_name()
        var text = self.query_text
        if is_script(text) and self.public:  # (the public copy: one SELECT at a time, inside the question's budgets)
            self.question_failed("The web copy asks one SELECT at a time")
            self.message = self.query_said
            self.version += 1
            return
        if is_script(text):  # (`name = …;` statements or a call: the Script window runs them, shown there, D-4925)
            self.query_open = False
            self.script.open = True
            var had = String(self.script.text.strip())
            if had == "" or had.startswith("rows = SELECT * FROM "):  # (empty, or only the window's own start)
                self.script.set_text(text)
            elif self.script.text.find(text).or_else(-1) < 0:  # (a person's script stays: the paste goes below it)
                self.script.set_text(had + "\n\n" + text)
            self.offer_script()
            self.run_script()
            return
        var asked = String(self.query_ask.strip())
        if asked != "":  # (a question in words: taught with the SQL beside it, or answered by what was taught, mojoui.asksql)
            if String(text.strip()) != "":
                self.book.teach(asked, text)
            else:
                text = self.book.sql_for(asked)
                if text == "":
                    self.question_failed("No SQL for that question yet: write it once below, and the question will run it from then on")
                    self.version += 1
                    return
        try:
            text = implied_sql(text, self.links)  # (JOIN LINKED: the joins the sheet's key links imply)
        except e:
            self.question_failed(String(e))
            self.message = String(e)
            self.version += 1
            return
        self.asked_sql = text
        if self.trace:
            print("ASK: " + ("\"" + asked + "\" → " if asked != "" else "") + text, flush=True)
        if self.work.ask(self.tables, text, self.name if self.has_table else String(""), self.frame, called, self.pal, self.starter.table_paths()):
            self.query_said = "Running…"
            self.say(Activity.running(called, 0.0, "SQL in the background"))
        else:
            self.question_failed(self.work.problem.copy())
            self.work.problem = ""
        self.version += 1

    def script_videos(self) -> VideoFunctions:
        """Every video card on the sheet, by its SQL name, for a script (each a table of its frames)."""
        var v = VideoFunctions()
        for k in range(len(self.media.cards)):
            ref c = self.media.cards[k]
            if c.kind == OBJ_VIDEO and c.player:
                var info = c.player.value().info
                if info.fps > 0 and info.frames > 0:
                    v.add(sql_name(c.title()), info.path, info.fps, info.frames)
        return v^

    def script_names(self) -> String:
        """What a script can read, by name: the sheet's table, every card's, every video's."""
        var names = String(sql_name(self.name)) if self.has_table else String("")
        for k in range(len(self.tables)):
            names += (", " if names != "" else "") + self.tables.sql_name_of(k)
        var v = self.script_videos()
        for k in range(len(v)):
            names += (", " if names != "" else "") + v.names[k] + " (video)"
        return names

    def offer_script(mut self):
        """The Script window's videos (and where each is playing) and the functions Apply offers."""
        var v = self.script_videos()
        var heads = List[Float64]()
        for k in range(len(self.media.cards)):
            ref c = self.media.cards[k]
            if c.kind == OBJ_VIDEO and c.player and v.find(sql_name(c.title())) >= 0:
                heads.append(c.player.value().state.t())
        var fns = materialize[VIDEO_FUNCTIONS]()
        for f in frame_models():
            fns.append(f)
        self.script.offer(v.names.copy(), heads^, fns^)

    def run_script(mut self):
        """The Script window's statements over the sheet's tables, its cards and its videos, as a job: each named result
        lands as a table card (the same name again: the same card)."""
        var text: String
        try:
            text = self.script.script()
        except e:
            self.script.said = String(e)
            self.version += 1
            return
        if String(text.strip()) == "":
            self.script.said = "Write a statement first: name = SELECT …;"
            self.version += 1
            return
        if self.trace:
            print("SCRIPT: run " + String(text.count("\n") + 1) + " lines: " + text.replace("\n", " ⏎ "), flush=True)
        if self.work.script(self.tables, text, self.name if self.has_table else String(""), self.frame, self.script_videos(), self.pal):
            self.script.said = "Running…"
            self.say(Activity.running("Script", 0.0, "in the background"))
        else:
            self.script.said = self.work.problem
            self.work.problem = ""
        self.version += 1

    def mark_applied(mut self, video: String, marks: List[Mark]):
        """The boxes a script's last call on a video found (made in its job: ScriptAnswer.marks), over that video's
        player; the boxes an earlier run drew on another video go."""
        for k in range(len(self.media.cards)):
            if self.media.cards[k].kind != OBJ_VIDEO or not self.media.cards[k].player:
                continue
            var name = sql_name(self.media.cards[k].title())
            if name == video:
                self.media.cards[k].player.value().set_marks(marks)
            elif name == self.script_marked:
                self.media.cards[k].player.value().set_marks(List[Mark]())
        self.script_marked = video
        if self.trace and video != "":
            print("MARKS: " + video + " " + String(len(marks)) + " boxes", flush=True)

    def export_recipe(mut self):
        """Export: the script, the last run's results as CSV and the applied section's clip, as a folder in your
        documents (a job)."""
        if self.recipe_job:
            self.script.said = "A recipe is being written already"
            return
        if len(self.script.results) == 0:
            self.script.said = "Run the script first: Export keeps a run's results"
            return
        var names = List[String]()
        var sheets = List[Sheet]()
        for n in self.script.results:
            var k = self.tables.find(n)
            if k >= 0:
                names.append(self.tables.sql_name_of(k))
                sheets.append(self.tables.cards[k].sheet.snapshot())
        var video = String("")
        var from_s = 0.0
        var to_s = 0.0
        var sec = self.script.applied_section()  # (what the script applied a function to: its clip)
        if sec:
            var v = self.script_videos()
            var at = v.find(sec.value()[0])
            if at >= 0:
                video = v.paths[at]
                from_s = sec.value()[1]
                to_s = sec.value()[2] if sec.value()[2] > 0 else Float64(v.frames[at]) / v.fps[at]
        var folder = next_recipe_folder(self.documents() + "/recipes")
        self.recipe_job = start_ui_job(RecipeJob(folder, self.script.text, names^, sheets^, video, from_s, to_s))
        self.script.said = "Writing the recipe…"
        self.say(Activity.running("Recipe", 0.0, "script, tables and clip"))

    def take_recipe(mut self):
        if not self.recipe_job or self.recipe_job.value().poll() == JOB_RUNNING:
            return
        var job = self.recipe_job.take()
        try:
            var r = job.result()
            self.script.said = "Exported " + String(len(r.files)) + " files to " + r.folder
            self.message = self.script.said
            if self.trace:
                print("RECIPE: exported " + r.folder + " " + String(len(r.files)) + " files, clip " + String(r.clip_frames) + " frames in " + fixed(r.milliseconds, 1) + " ms", flush=True)
            self.say(Activity.done("Recipe", String(len(r.files)) + " files"))
        except e:
            self.script.said = "Couldn't export the recipe: " + String(e)
            if self.trace:
                print("RECIPE: failed " + String(e), flush=True)
        self.version += 1

    def open_recipe(mut self):
        """Open recipe: a saved script, here; its questions (${…}) asked anew, Run runs it on this sheet."""
        if not visitor_path_ok(self.script.recipe_path, self.documents()) or not self.path_allowed(self.script.recipe_path):
            self.script.said = "On the web copy a recipe opens from your own files only"
            self.version += 1
            return
        try:
            var text = read_recipe(String(self.script.recipe_path.strip()))
            self.script.set_text(text)
            self.offer_script()
            var n = len(self.script.params)
            self.script.said = "Opened: " + (String(n) + (" question" if n == 1 else " questions") + " to answer, then Run" if n > 0 else "Run it")
            self.script.log = List[String]()  # (the last run's lines belong to the script that ran, not this one)
            self.script.results = List[String]()
            if self.trace:
                print("RECIPE: opened " + self.script.recipe_path + " asks " + ", ".join(self.script.params), flush=True)
        except e:
            self.script.said = String(e)

    def script_landed(mut self, var a: ScriptAnswer):
        """A script's results, each placed as a card (or into the card of the same name), its log kept for the window."""
        var names = List[String]()
        for i in range(len(a.cards)):  # (indexed: a card isn't Copyable)
            names.append(a.cards[i].name)
        if self.trace:
            for l in a.log:
                print("SCRIPT: " + l, flush=True)
            if a.problem != "":
                print("SCRIPT: problem " + a.problem, flush=True)
        var placed = 0
        while len(a.cards) > 0:
            var card = a.cards.pop(0)
            var called = card.name
            try:
                var mine = self.tables.find(called)
                if mine >= 0 and self.tables.cards[mine].note != "a script":
                    raise Error(called + " is a table on this sheet already: give the result another name")
                var w = self.card_width(card.sheet.columns())
                var at = self.tables.find(called)
                var spot = self.free_place(w, 320) if at < 0 else (self.tables.cards[at].x, self.tables.cards[at].y)
                var k = self.tables.adopt(card^, spot[0], spot[1], w, 320)
                self.reveal_table(k)
                placed += 1
                if self.trace:
                    print("QUERY: " + called + " " + String(self.tables.cards[k].sheet.rows()) + " rows", flush=True)
            except e:
                a.problem = String(e)
        self.timed(a.milliseconds)
        self.script.ran(a.log.copy(), a.problem, names^)
        self.mark_applied(a.marked, a.marks)
        if a.problem != "":
            self.message = "Script: " + a.problem
            self.say(Activity.error("Script", a.problem))
        else:
            self.script.said = String(placed) + " results in " + fixed(shown_ms(a.milliseconds), 1) + " ms"
            self.message = "Script: " + self.script.said
            self.say(Activity.done("Script", self.script.said))
        self.version += 1

    def answer_landed(mut self, var a: Answer):
        var ms = a.milliseconds
        var place = a.place
        var called = a.card.name
        try:
            var w = self.card_width(a.card.sheet.columns())
            if len(self.links) > 0:  # (it gets Export pack below: room for its title bar)
                w = max(w, ACTION_MIN_W)
            var spot = self.free_place(w, 320)
            var again = self.tables.find(called) >= 0
            var k = self.tables.adopt(a^.take_card(), spot[0], spot[1], w, 320)
            if self.is_dataset():
                episode_formats(self.tables.cards[k].sheet)
            if not again or called != self.story_log():  # (the story's log follows the picked run where it is)
                self.reveal_table(k)
            self.timed(ms)
            self.links.forget_derived(called)  # (where its columns came from: a row of it follows like a row of its source)
            for l in lineage(self.asked_sql):
                for j in range(len(self.tables)):
                    if j != k and self.tables.sql_name_of(j) == l.table:
                        self.links.derive(Link.key(End(called, l.column), End(self.tables.cards[j].name, l.source), BY_AGENT))
                if self.has_table and sql_name(self.name) == l.table:  # (the sheet's own table: its rows follow too)
                    self.links.derive(Link.key(End(called, l.column), End(self.name, l.source), BY_AGENT))
            if self.is_dataset():  # (SELECT *, or a bare or quoted name: an answer with the episodes' camera plays its rows too)
                var played = List[String]()
                for l in self.links.items:
                    if l.kind == LINK_KEY and l.a.card == self.name and l.b.column == "file" and self.tables.cards[k].sheet.index(l.a.column) >= 0:
                        played.append(l.a.column)
                for c in played:
                    self.links.derive(Link.key(End(called, c), End(self.name, c), BY_AGENT))
            if len(self.links) > 0:
                self.tables.cards[k].act_with("Export pack", "download", "export-pack", "A PDF and a video clip for every row of " + self.tables.cards[k].name + ": what its links reach (the video's frame, the document's page, the linked rows), in your documents' pack folder")
            self.query_said = grouped(self.tables.cards[k].sheet.rows()) + " rows in " + fixed(shown_ms(ms), 1) + " ms" + place
            self.query_open = False
            self.qb.record_success(called, self.tables.cards[k].sheet.rows(), ms, place)
            self.refresh_report_source(called)
            self.message = called + ": " + self.query_said
            if self.trace:
                print("QUERY: " + called + " " + String(self.tables.cards[k].sheet.rows()) + " rows")
            self.say(Activity.done(called, self.query_said))
            if self.story.tour_active:
                self.know_tables()
                self.resolve_links()
                _ = self.apply_pending_tour_seek()
                _ = self.sync_time_tables(reveal=True)
                self.tour_layout(reveal=True)
                self.ask_tour_question()
        except e:
            self.question_failed(String(e))
        self.version += 1

    def seek_to_row(mut self, row: Int):
        """A row of an analysis selected: its video shows that moment (the row's t)."""
        if self.video.found_path == "" or self.source != self.video.found_path or row < 0:
            return
        var t = self.frame.index("t")
        var k = self.card_of(self.video.found_path)
        if t < 0 or k < 0 or not self.media.cards[k].player or self.frame.is_null(t, row):
            return
        self.media.cards[k].player.value().seek(Float64(self.frame.value(t, row)) / 1000.0)

    def imported(mut self, path: String, var imp: CsvImport, var sheet: Sheet, var shapes: List[List[Float64]]):
        """A file read (here or by a job): its Import step."""
        self.use_table(sheet^)
        self.imp = imp^
        self.source = path
        self.data_source = path
        self.doc_path = ""
        self.ref_only_source = ""
        self.name = file_stem(path)
        self.preview = DataGrid()
        self.preview.browse = True
        self.preview.prepare(self.frame, self.font, self.pal)
        self.preview.histograms = shapes^
        self.import_col = 0
        self.screen = IMPORT
        self.message = ""
        remember(APP, path, self.recent)
        if self.story.phase == STORY_SHEET and path == self.starter.path(self.starter.sheet):
            self.story_sheet_read()

    def shape_of(self, c: Int) -> List[Float64]:
        """A column's distribution over every row, for the header's small histogram."""
        try:
            return shape_of(self.frame, c)
        except:
            return List[Float64]()

    def open_sample(mut self):
        self.story.close()
        self.tour_seek_pending = -1.0
        var rows = 1_000_000
        var asked = environment("OMX_ROWS")
        if asked != "":
            try:
                rows = max(Int(asked), 1000)
            except:
                pass
        try:
            self.use_table(Sheet(sample_table(rows).share()))
        except e:
            self.message = String(e)
            self.version += 1
            return
        self.source = "sample"
        self.data_source = ""
        self.doc_path = ""
        self.ref_only_source = ""
        self.name = "orders"
        self.to_sheet()

    def open_blank(mut self):
        self.story.close()
        self.tour_seek_pending = -1.0
        try:
            self.use_table(Sheet(blank_table().share()))
        except e:
            self.message = String(e)
            self.version += 1
            return
        self.source = "blank"
        self.data_source = ""
        self.doc_path = ""
        self.ref_only_source = ""
        self.name = "Table 1"
        self.to_sheet()

    def to_sheet(mut self):
        self.screen = SHEET
        self.learn.reset()  # (a new sheet: no label column yet)
        self.charts.forget()  # (the objects go: their jobs would land on the new ones)
        self.held = List[Tuple[Int, SheetObject]]()
        self.objects = List[SheetObject]()
        self.source_card = ""
        self.media.clear()  # (a new sheet starts without the old one's videos and pictures)
        self.tables.clear()  # (and its extra tables)
        self.tracks.clear()  # (and its logs)
        self.editor = None
        self.table_title = ""
        self.video.found_path = ""
        self.found_table = ""
        self.active = -1
        self.tiles = List[ReportTile]()
        self.filter = ReportFilter(-1, 0)
        self.sheet_tab = 0
        self.sheet_name = self.name
        self.report_name = "Report"
        self.renaming = -1
        self.picking = 0
        var nums = self.numbers()
        var money = self.first_number()  # (the first decimal column: revenue rather than an order number)
        self.report_col = money if self.frame.kind(money) == DECIMAL else (nums[0] if len(nums) > 0 else 0)  # (no number column: the first, for Distinct and Count)
        self.table_x = 0
        self.table_y = 0
        self.table_w = 0
        self.table_h_set = 0
        self.seen_edits = self.frame.edits()
        self.grid = DataGrid()
        self.grid.prepare(self.frame, self.font, self.pal)
        for c in range(self.frame.stored()):
            if self.frame.kind(c) == TEXT:
                self.grid.fit(c, self.frame, self.font, self.pal)
        self.grid.select(0, min(self.first_number(), self.frame.columns() - 1))
        self.select_cell(self.grid.cur_row, self.grid.cur_col)
        self.message = ("Imported " + grouped(self.frame.rows()) + " rows from " + file_name(self.source)) if self.source != "sample" and self.source != "blank" else ""
        if self.frame.streamed():
            self.message = "Streamed from " + file_name(self.source) + ": your edits are kept beside it until you save"
        self.version += 1

    def numbers(self) -> List[Int]:
        """The columns a chart or tile can sum (numbers and formulas)."""
        return number_columns(self.frame)

    def texts(self) -> List[Int]:
        """The columns a chart or pivot can group by."""
        return text_columns(self.frame)

    def groupings(self) -> List[Int]:
        return groupings_of(self.frame)

    def names_of(self, cols: List[Int]) -> List[String]:
        return column_names(self.frame, cols)

    # ---------- which table a pivot reads ----------

    def pivot_source(self) -> String:
        """The table a new pivot reads, by its card's name ("" the sheet's own): the card last picked, else the sheet's
        own table, else (that one has nothing to group or sum) the first card that has."""
        if self.tables.named(self.source_card) >= 0:
            return self.source_card
        if len(groupings_of(self.frame)) > 0 and len(number_columns(self.frame)) > 0:
            return ""
        for k in range(len(self.tables)):
            if len(groupings_of(self.tables.cards[k].sheet)) > 0 and len(number_columns(self.tables.cards[k].sheet)) > 0:
                return self.tables.cards[k].name
        return ""

    def fit_pivot(mut self, k: Int):
        """Pivot k's card as tall as its rows, from 340 up to what the window shows (more scroll inside it). One that
        grew over a neighbour on the free canvas moves to the first free place."""
        var h = min(max(pivot_height(self.objects[k]), 340), max(340, self.board_h() - 16))
        if h == self.objects[k].h:
            return
        var grew = h > self.objects[k].h
        self.objects[k].h = h
        if grew and self.free and self.overlapped(1 + k):
            var spot = self.free_place(self.objects[k].w, h, k)
            self.objects[k].x = spot[0]
            self.objects[k].y = spot[1]
        self.reveal = 1 + k
        self.reveal_count += 1

    def overlapped(self, i: Int) -> Bool:
        """Whether card i (card_tags' order) lies over another."""
        var rects = self.card_rects()
        if not (0 <= i < len(rects)):
            return False
        ref a = rects[i]
        for j in range(len(rects)):
            ref b = rects[j]
            if j != i and a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h:
                return True
        return False

    def read_pivot(self, mut o: SheetObject) raises:
        """Pivot o's numbers from the table it reads, on this thread. A card's table is read here only up to SCAN_MOST
        rows (no job reads a card: a longer one raises, saying what to do); its columns' names and which copy of the card
        was read are remembered, for follow_sources."""
        if o.source == "":
            compute(o, self.frame)
            return
        var j = self.tables.named(o.source)
        if j < 0:
            raise Error("there is no table called " + o.source)
        ref sheet = self.tables.cards[j].sheet
        if sheet.rows() > SCAN_MOST:
            var sql = self.tables.sql_name_of(j, self.sheet_name)
            raise Error(o.source + " has " + grouped(sheet.rows()) + " rows and a table card's pivot reads up to " + grouped(SCAN_MOST)
                        + ": group it with a query first (SELECT …, COUNT(*) AS n FROM " + sql + " GROUP BY …) and pivot that answer")
        compute(o, sheet)
        o.source_names = [sheet.name(o.value), sheet.name(o.group), sheet.name(o.across) if o.across >= 0 else String("")]
        o.stamp = self.source_stamp(j)

    def put_pivot(mut self, k: Int, var o: SheetObject):
        """A computed pivot takes pivot k's place on the sheet (where the card is now)."""
        o.x = self.objects[k].x
        o.y = self.objects[k].y
        o.w = self.objects[k].w
        o.h = self.objects[k].h
        self.objects[k] = o^

    def wanted_pivot(self, k: Int) -> SheetObject:
        """Pivot k as last asked for: what a job is still computing, else what the card shows."""
        var asked = self.charts.wanted(k)
        return asked.value().copy() if asked else self.objects[k].copy()

    def change_pivot(mut self, k: Int, var want: SheetObject, said: String):
        """Pivot k reads what `want` says (its table and columns). It's computed before it's put in place, so a choice
        that can't be computed leaves the card and its dropdowns as they were. The sheet's own table, when long, is
        computed by a job: the card keeps its old numbers until they land (poll_jobs)."""
        var later = want.source == "" and (self.big() or (self.objects[k].source != "" and self.frame.rows() > SCAN_MOST))
        try:
            if later:
                var why = pivot_too_big(want, self.frame)
                if why != "":
                    raise Error(why)
                self.ask_chart(k, want)
                self.message = "Computing " + object_title(want, self.frame)
            else:
                self.read_pivot(want)
                self.charts.drop(k, self.frame)  # (a choice still being computed is overtaken: it mustn't land on this one)
                self.put_pivot(k, want^)
                self.fit_pivot(k)
                self.message = said
        except e:
            self.message = "Couldn't compute: " + String(e)
        self.version += 1

    def source_stamp(self, j: Int) -> Int:
        return self.tables.cards[j].stamp * 1_000_000_000 + self.tables.cards[j].sheet.edits()

    def follow_sources(mut self):
        """Every pivot of a table card again when that card changed (edited, or replaced by a query of the same name:
        its columns are found by name), and gone when the card, or a column it reads, is."""
        var k = 0
        while k < len(self.objects):
            if self.objects[k].source == "":
                k += 1
                continue
            var j = self.tables.named(self.objects[k].source)
            if j >= 0 and self.source_stamp(j) == self.objects[k].stamp:
                k += 1
                continue
            var why = String("its table was closed")
            var ok = j >= 0
            var want = self.objects[k].copy()
            if ok:
                ref sheet = self.tables.cards[j].sheet
                var names = want.source_names.copy()
                var value = sheet.index(names[0]) if len(names) == 3 else -1
                var group = sheet.index(names[1]) if len(names) == 3 else -1
                var across = sheet.index(names[2]) if len(names) == 3 and names[2] != "" else -1
                ok = (value >= 0 and (sheet.kind(value) == INT or sheet.kind(value) == DECIMAL) and group >= 0 and sheet.kind(group) == TEXT
                      and (len(names) == 3 and (names[2] == "" or (across >= 0 and sheet.kind(across) == TEXT))))
                why = "its table no longer has those columns"
                if ok:
                    want.value = value
                    want.group = group
                    want.across = across
            if ok:
                try:
                    self.read_pivot(want)
                    self.put_pivot(k, want^)
                except e:
                    ok = False
                    why = String(e)
            if ok:
                k += 1
            else:
                self.message = "Removed the pivot of " + self.objects[k].source + ": " + why
                self.remove_object(k)
            self.version += 1

    def remove_object(mut self, k: Int):
        _ = self.objects.pop(k)
        self.charts.remove(k, self.frame)  # (its job goes; the ones after it move down a ref and carry on)
        var held = List[Tuple[Int, SheetObject]]()
        for h in self.held:
            if h[0] != k:
                held.append((h[0] - 1 if h[0] > k else h[0], h[1].copy()))
        self.held = held^
        self.chart_undo = List[Tuple[Int, Int, SheetObject]]()  # (refs after it moved: its changes can't be undone any more)
        self.asking = -1
        if self.active == k:
            self.active = -1  # (the one shown was removed: show none)
        elif self.active > k:
            self.active -= 1  # (the same object, one place earlier)
        if self.active < 0 and self.insp_tab == 2:
            self.insp_tab = 1
        self.version += 1

    def index_in(self, cols: List[Int], col: Int) -> Int:
        for k in range(len(cols)):
            if cols[k] == col:
                return k
        return 0

    def refresh(mut self):
        """Every chart, pivot and tile again (after an edit or a change to one)."""
        self.seen_edits = self.frame.edits()
        for k in range(len(self.objects)):
            var asked = self.charts.wanted(k)  # (a pivot switching to this table: ask again with what was chosen)
            var switching = Bool(asked) and self.objects[k].kind == OBJ_PIVOT
            if self.objects[k].source != "" and not switching:  # (a table card's pivot: follow_sources keeps it)
                continue
            if self.big() or switching:
                self.ask_chart(k, self.wanted_pivot(k) if switching else self.objects[k].copy())
                continue
            try:
                compute(self.objects[k], self.frame)
            except e:  # (one that can't: the others still follow)
                self.message = "Couldn't compute: " + String(e)
        try:
            var empty_filter = ReportFilter(-1, 0)
            for k in range(len(self.tiles)):
                var sj = self.tile_sheet_index(self.tiles[k].source)
                if sj >= 0:
                    compute_tile(self.tiles[k], self.tables.cards[sj].sheet, empty_filter)
                elif sj == -1:
                    compute_tile(self.tiles[k], self.frame, self.filter)
        except e:
            self.message = "Couldn't compute: " + String(e)
        self.version += 1

    def insert_card_pivot(mut self, source: String):
        """Insert > Pivot table on a table card: its picked column summed (else its first number), by its two text
        columns with the fewest values, placed where no card is."""
        var j = self.tables.named(source)
        var texts = groupings_of(self.tables.cards[j].sheet)
        var nums = number_columns(self.tables.cards[j].sheet)
        if len(texts) == 0 or len(nums) == 0:
            self.message = "A pivot needs a number column and a text column to group by: " + source + " has no such pair"
            self.version += 1
            return
        var cur = self.tables.cards[j].grid.cur_col
        var value = cur if cur in nums else nums[0]
        var width = self.sheet_width()
        var w = max(width - 520 - 16, 520)
        var by = down_and_across(self.tables.cards[j].sheet, texts)
        var obj = SheetObject.pivot(value, by[0], by[1], 0, 0, w, 340)
        obj.source = source
        try:
            self.read_pivot(obj)
        except e:
            self.message = "Couldn't compute the pivot: " + String(e)
            self.version += 1
            return
        var spot = self.free_place(w, 340)
        obj.x = spot[0]
        obj.y = spot[1]
        self.message = "Pivot of " + source + ": " + object_title(obj, self.tables.cards[j].sheet) + " (" + fixed(shown_ms(obj.milliseconds), 1) + " ms on " + self.tables.cards[j].sheet.last_device() + ")"
        self.objects.append(obj^)
        self.sidecar_auto_open(SC_CHARTS)
        self.active = len(self.objects) - 1
        self.insp_tab = 2
        self.fit_pivot(self.active)
        self.reveal = self.active + 1
        self.reveal_count += 1
        self.version += 1

    def ask_views(self) -> List[View]:
        """The ask field and what it said last (under the chart being asked about)."""
        var out = List[View]()
        out.append(TextField(self.ask_text, "Ask: top 3, unpaid, as a line", on_change=ASK_CHANGE, on_submit=ASK_SUBMIT).fill().tag("ask"))
        out.append(Text(self.ask_said if self.ask_said != "" else "Or tap any coloured word", CAPTION).tag("ask-said"))
        return out^

    def has_chart(self, cref: Int) -> Bool:
        """Whether `cref` names a chart: a sheet chart (0…39) or a Report chart tile (TILE_REF + k)."""
        if cref >= TILE_REF:
            return cref - TILE_REF < len(self.tiles) and self.tiles[cref - TILE_REF].kind == TILE_CHART
        return 0 <= cref < len(self.objects) and self.objects[cref].kind == OBJ_CHART

    def chart_of(self, cref: Int) -> SheetObject:
        return self.tiles[cref - TILE_REF].chart.copy() if cref >= TILE_REF else self.objects[cref].copy()

    def set_chart(mut self, cref: Int, var c: SheetObject, logged: Bool = True):
        """A chart's new spec: computed (a tile through the Report's filter) and only then put back and logged for Undo
        (one step per change: a word's choice, an ask, an inspector control); a spec that can't be computed changes
        nothing and says why."""
        var before = self.chart_of(cref)
        start_move(c, before)  # (the bars move from what they showed)
        try:
            if cref >= TILE_REF:
                var t = self.tiles[cref - TILE_REF].copy()
                t.chart = c^
                t.col = t.chart.value  # (compute_tile reads the tile's column and group)
                t.group = t.chart.group
                var sj = self.tile_sheet_index(t.source)
                if sj == -2:
                    self.message = "Source '" + t.source + "' is closed"
                    self.version += 1
                    return
                if sj >= 0:
                    var empty_filter = ReportFilter(-1, 0)
                    compute_tile(t, self.tables.cards[sj].sheet, empty_filter)
                    self.message = object_title(t.chart, self.tables.cards[sj].sheet)
                else:
                    compute_tile(t, self.frame, self.filter)
                    self.message = object_title(t.chart, self.frame)  # (the chart's short title: its sentence and its time are on it)
                self.tiles[cref - TILE_REF] = t^
            elif self.big():  # (its words change now; its numbers come from a job and the bars move when they land)
                self.message = object_title(c, self.frame)
                self.hold(cref)
                self.ask_chart(cref, c)
                var keep = self.objects[cref].copy()
                take_numbers(c, keep)  # (its own numbers stay the old ones until the new land: the picture is the held one)
                c.moved = MOVE_FRAMES
                self.objects[cref] = c^
            else:
                compute(c, self.frame)
                self.message = object_title(c, self.frame)
                self.objects[cref] = c^
            if logged:
                self.chart_undo.append((self.frame.undo_depth(), cref, before^))
            self.lit = List[Int]()  # (an ask sets its own marks after this)
        except e:
            self.message = "Couldn't compute that chart: " + String(e)
        self.version += 1

    def editing_at(self, m: Int) -> Bool:
        """Whether the grid this key went to (the sheet's, or table card k's) is editing a cell, on screen or scrolled out of
        sight: its Esc cancels the edit and leaves the docked panel alone. Only that grid: another card's leftover edit
        never makes Esc dead (review rounds 3 and 4, D-7627)."""
        if m == GRID:
            return self.grid.editing
        for k in range(len(self.tables)):
            if m == self.tables.msg(k) + TC_GRID:
                return self.tables.cards[k].grid.editing
        return False

    def show_inspector(mut self):
        """The inspector itself in the dock (a chart picked or its word tapped): any other panel there gives way (goal 76)."""
        self.inspector_open = True
        self.links_open = False
        self.story.inspector_open = False
        self.learn.open = False
        self.retile()

    def close_panels(mut self):
        """Every right-hand panel closes (a panel's ✕, Esc on the sheet): the board takes their width (goal 76)."""
        self.inspector_open = False
        self.links_open = False
        self.story.inspector_open = False
        self.learn.open = False
        self.retile()

    def follow_tab(mut self):
        """Sync legacy sheet_tab and ribbon_at with the 3-tab destination ribbon (Data=0, Queries=1, Report=2)."""
        self.ribbon_at = self.dest
        if self.dest == DEST_REPORT:
            self.sheet_tab = 1
        elif self.dest == DEST_QUERIES:
            self.sheet_tab = 0
            self.qb.ensure_default(sql_name(self.name) if self.name != "" else String("data"))
        else:
            self.sheet_tab = 0

    def set_dest(mut self, dest: Int):
        """Switch between Data (0), Queries (1), and Report (2) cleanly."""
        self.dest = max(0, min(dest, DEST_REPORT))
        self.renaming = -1
        self.picking = 0
        self.follow_tab()
        self.version += 1

    def has_sidecar_content(self) -> Bool:
        """True when there is linked media, synced signals, documents, or sheet charts to dock in the sidecar."""
        return len(self.media) > 0 or len(self.tracks) > 0 or len(self.docs) > 0 or len(self.objects) > 0

    def sidecar_right_active(self) -> Bool:
        return (self.dest == DEST_DATA and not self.tour_focused() and not self.inspector_open
                and self.sidecar.dock == DOCK_RIGHT and self.has_sidecar_content())

    def sidecar_bottom_active(self) -> Bool:
        return (self.dest == DEST_DATA and not self.tour_focused()
                and self.sidecar.dock == DOCK_BOTTOM and self.has_sidecar_content())

    def sidecar_auto_open(mut self, tab: Int):
        """When linked media, signals, docs or a chart arrives, dock the sidecar on the right if it was off."""
        if self.sidecar.dock == DOCK_OFF:
            self.sidecar.open_default()
        if self.sidecar.dock == DOCK_RIGHT and self.dest == DEST_DATA:
            self.inspector_open = False
        self.sidecar.tab = tab

    def is_row_marked(self, row: Int) -> Bool:
        if row < 0:
            return False
        for r in self.marked:
            if r == row:
                return True
        return False

    def toggle_mark(mut self):
        """Spotfire-style marking: toggle ★ on the current primary-table row without touching filters."""
        if self.active_table != 0:
            self.message = "Marking ★ applies to the primary table"
            self.version += 1
            return
        var row = self.grid.cur_row
        if row < 0 or row >= self.frame.rows():
            self.message = "Select a row to mark"
            self.version += 1
            return
        for i in range(len(self.marked)):
            if self.marked[i] == row:
                _ = self.marked.pop(i)
                self.message = "Unmarked row " + grouped(row + 1) + " (" + String(len(self.marked)) + " marked)"
                self.version += 1
                return
        self.marked.append(row)
        sort(self.marked)
        self.message = "Marked ★ row " + grouped(row + 1) + " (" + String(len(self.marked)) + " marked)"
        self.version += 1

    def jump_next_marked(mut self):
        """Jump selection to the next marked row (wrapping around) and follow linked video/signals."""
        var valid = List[Int]()
        for r in self.marked:
            if 0 <= r < self.frame.rows():
                valid.append(r)
        self.marked = valid^
        if len(self.marked) == 0:
            self.message = "No marked rows yet (use Mark ★ on any row)"
            self.version += 1
            return
        var cur = self.grid.cur_row
        var target = self.marked[0]
        for r in self.marked:
            if r > cur:
                target = r
                break
        self.dest = DEST_DATA
        self.active_table = 0
        self.follow_tab()
        var col = max(self.grid.cur_col, 0)
        self.grid.select(target, col)
        self.grid.reveal_cell(target, col, self.frame)
        self.select_cell(target, col)
        if (target != self.followed_row or self.links.changed != self.followed_links) and len(self.links.for_card(self.name)) > 0:
            self.followed_row = target
            self.followed_links = self.links.changed
            self.follow_selection(self.sheet_selection(), -1)
        self.message = "★ Marked row " + grouped(target + 1) + " (" + String(len(self.marked)) + " total)"
        self.version += 1

    def jump_prev_marked(mut self):
        """Jump selection to the previous marked row (wrapping around) and follow linked video/signals."""
        var valid = List[Int]()
        for r in self.marked:
            if 0 <= r < self.frame.rows():
                valid.append(r)
        self.marked = valid^
        if len(self.marked) == 0:
            self.message = "No marked rows yet (Ctrl+M to mark any row)"
            self.version += 1
            return
        var cur = self.grid.cur_row
        var target = self.marked[len(self.marked) - 1]
        for i in range(len(self.marked) - 1, -1, -1):
            if self.marked[i] < cur:
                target = self.marked[i]
                break
        self.dest = DEST_DATA
        self.active_table = 0
        self.follow_tab()
        var col = max(self.grid.cur_col, 0)
        self.grid.select(target, col)
        self.grid.reveal_cell(target, col, self.frame)
        self.select_cell(target, col)
        if (target != self.followed_row or self.links.changed != self.followed_links) and len(self.links.for_card(self.name)) > 0:
            self.followed_row = target
            self.followed_links = self.links.changed
            self.follow_selection(self.sheet_selection(), -1)
        self.message = "★ Marked row " + grouped(target + 1) + " (" + String(len(self.marked)) + " total)"
        self.version += 1

    def toggle_sidecar_playback(mut self) -> Bool:
        """Play or pause the first loaded video in the sidecar (Space on the grid)."""
        for v in range(len(self.media.cards)):
            if self.media.cards[v].player:
                if self.media.cards[v].player.value().state.playing:
                    self.media.cards[v].player.value().state.pause()
                    self.message = "Paused video"
                else:
                    self.media.cards[v].player.value().state.play()
                    self.message = "Playing video"
                _ = self.sync_time_tables(force=False, reveal=True)
                self.version += 1
                return True
        return False

    def tile_sheet_index(self, source: String) -> Int:
        """-1 for the primary sheet, k >= 0 for self.tables.cards[k], or -2 when a named source is missing/closed."""
        if source == "" or source == self.sheet_name:
            return -1
        var j = self.tables.named(source)
        return j if j >= 0 else -2

    def source_names(self) -> List[String]:
        var out = List[String]()
        out.append(self.sheet_name)
        for k in range(len(self.tables)):
            out.append(self.tables.cards[k].name)
        return out^

    def report_source_clamped(self) -> Int:
        return self.report_source if 0 <= self.report_source <= len(self.tables) else 0

    def report_source_name(self) -> String:
        var idx = self.report_source_clamped()
        return "" if idx == 0 else self.tables.cards[idx - 1].name

    def refresh_report_source(mut self, source_name: String):
        """Recompute any live Report tiles bound to `source_name` after a query re-run."""
        var j = self.tables.named(source_name)
        if j < 0:
            return
        var empty_filter = ReportFilter(-1, 0)
        for k in range(len(self.tiles)):
            if self.tiles[k].source == source_name:
                try:
                    compute_tile(self.tiles[k], self.tables.cards[j].sheet, empty_filter)
                except:
                    pass

    def schema_lines(self) -> List[String]:
        """Compact table + column reference lines for the Queries workspace left rail."""
        var out = List[String]()
        if self.has_table:
            var cols = String("")
            var n = min(self.frame.columns(), 6)
            for c in range(n):
                cols += (", " if c > 0 else "") + self.frame.name(c)
            if self.frame.columns() > n:
                cols += ", +" + String(self.frame.columns() - n)
            out.append(sql_name(self.name) + " (" + grouped(self.frame.rows()) + "r): " + cols)
        for k in range(len(self.tables)):
            ref s = self.tables.cards[k].sheet
            var cols = String("")
            var n = min(s.columns(), 5)
            for c in range(n):
                cols += (", " if c > 0 else "") + s.name(c)
            if s.columns() > n:
                cols += ", +" + String(s.columns() - n)
            out.append(self.tables.sql_name_of(k) + " (" + grouped(s.rows()) + "r): " + cols)
        if len(self.links) > 0:
            out.append("Links: " + String(len(self.links)) + " active (JOIN LINKED works)")
        return out^

    def ask_here(mut self, cref: Int):
        """The ask field moves to chart `cref` (its last reply and marks go with the old one)."""
        if cref != self.asking:
            self.asking = cref
            self.ask_said = ""
            self.ask_text = ""
            self.lit = List[Int]()
            self.insp_page = 0

    def table_h(self) -> Int:
        if self.table_h_set > 0:
            return self.table_h_set
        return TABLE_H if len(self.objects) + len(self.media) > 0 else self.grid_h() - 30  # (the Board keeps 30 pt under it)

    def board_h(self) -> Int:
        """The room under the formula bar (and story rail when active): the Board is this tall at least."""
        var rh = rail_height(self.view_w) if self.story.tour_active else 0
        if self.tour_phone():
            return max(TILE_MIN_H, self.win_h - rh - 2 * BOARD_PAD)
        if self.tour_focused():
            return max(TILE_MIN_H, self.win_h - rh - 2 * BOARD_PAD - 30)
        var bottom_dock = self.sidecar.height + 1 if self.sidecar_bottom_active() else 0
        return max(TILE_MIN_H, self.win_h - SHELL_CHROME_H - self.ribbon_h() - rh - bottom_dock)

    def card_tags(self) -> List[String]:
        """The Board's cards by their tags, in the Board's order (sheet_screen): the table, the objects, the media, the
        table cards, the logs, the documents."""
        var out = List[String]()
        if self.screen != SHEET:
            return out^
        out.append("table")
        for k in range(len(self.objects)):
            out.append(("chart" if self.objects[k].kind == OBJ_CHART else "pivot") + String(k))
        for k in range(len(self.media)):
            out.append(("video" if self.media.cards[k].kind == OBJ_VIDEO else "image") + String(k))
        for k in range(len(self.tables)):
            out.append("tablecard" + String(k))
        for k in range(len(self.tracks)):
            out.append("track" + String(k))
        for k in range(len(self.docs)):
            out.append("documents" + String(k))
        return out^

    def card_rects(self) -> List[TileRect]:
        """Where each card is now, in card_tags' order."""
        var out = List[TileRect]()
        if self.screen != SHEET:
            return out^
        out.append(TileRect(self.table_x, self.table_y, self.table_w if self.table_w > 0 else self.sheet_width(), self.table_h()))
        for k in range(len(self.objects)):
            out.append(TileRect(self.objects[k].x, self.objects[k].y, self.objects[k].w, self.objects[k].h))
        for k in range(len(self.media)):
            ref c = self.media.cards[k]
            out.append(TileRect(c.x, c.y, c.w, c.h))
        for k in range(len(self.tables)):
            ref t = self.tables.cards[k]
            out.append(TileRect(t.x, t.y, t.w, t.h))
        for k in range(len(self.tracks)):
            ref r = self.tracks.cards[k]
            out.append(TileRect(r.x, r.y, r.w, r.h))
        for k in range(len(self.docs)):
            ref d = self.docs[k].card
            out.append(TileRect(d.x, d.y, d.w, d.h))
        return out^

    def set_card_rect(mut self, i: Int, r: TileRect):
        """Card i (card_tags' order) to rect r."""
        var k = i - 1
        if i == 0:
            self.table_x = r.x
            self.table_y = r.y
            self.table_w = r.w
            self.table_h_set = r.h
            return
        if k < len(self.objects):
            self.objects[k].x = r.x
            self.objects[k].y = r.y
            self.objects[k].w = r.w
            self.objects[k].h = r.h
            return
        k -= len(self.objects)
        if k < len(self.media):
            ref c = self.media.cards[k]
            c.x = r.x
            c.y = r.y
            c.w = r.w
            c.h = r.h
            return
        k -= len(self.media)
        if k < len(self.tables):
            ref t = self.tables.cards[k]
            t.x = r.x
            t.y = r.y
            t.w = r.w
            t.h = r.h
            return
        k -= len(self.tables)
        if k < len(self.tracks):
            ref q = self.tracks.cards[k]
            q.x = r.x
            q.y = r.y
            q.w = r.w
            q.h = r.h
            return
        k -= len(self.tracks)
        if k < len(self.docs):
            ref d = self.docs[k].card
            d.x = r.x
            d.y = r.y
            d.w = r.w
            d.h = r.h
            d.version += 1

    def retile(mut self):
        """The tiles follow the cards (a new one splits the card last touched, a closed one's space goes to its
        neighbour), then every card takes its tile's place in the Board's current size (mojoui.boardtiles)."""
        if self.screen != SHEET:  # (another screen over the sheet: the tiles wait for it)
            return
        if self.story.tour_active:
            self.tour_layout()
            return
        if self.free:  # (a free canvas: new cards go to the first free spot, the rest stay put; a lone table the person hasn't
            var tags = self.card_tags()  # touched fills the window, as it always has)
            var places = self.fb.sync(tags, self.card_rects(), self.sheet_width(), self.board_h())
            if len(places) == 1 and not self.table_touched:
                places[0] = TileRect(0, 0, self.sheet_width(), self.board_h())
            self.place_cards(places)
            return
        try:
            self.place_cards(self.board_tiles.sync(self.card_tags(), self.card_rects(), self.sheet_width(), self.board_h()))
        except e:
            if self.trace:
                print("TILES: " + String(e), flush=True)

    def place_cards(mut self, places: List[TileRect], redraw: Bool = True):
        """Every card to its place (only the ones that moved: a card's version changes when it does). `redraw` False: the
        canvases keep their versions (a free canvas's drag: a canvas whose size changed is drawn again by its host anyway,
        and the others don't change; goal 78 review 1)."""
        var cur = self.card_rects()
        var moved = False
        for i in range(min(len(places), len(cur))):
            if not (places[i] == cur[i]):
                self.set_card_rect(i, places[i])
                moved = True
        if moved and redraw:
            self.version += 1

    def first_number(self) -> Int:
        for c in range(self.frame.columns()):
            if self.frame.kind(c) == DECIMAL:
                return c
        return 0

    # ---------- the selection and its totals ----------

    def select_cell(mut self, row: Int, col: Int):
        self.seek_to_row(row)
        self.edit_text = self.frame.plain_text(col, row) if row >= 0 and col >= 0 else ""
        if self.grid.has_block():  # a block: its own figures (a drag sends one per cell crossed: no column totals)
            self.block_lines = self.block_status()
            self.column_stats()  # (the inspector follows the selected cell's column during a block too)
        else:
            self.block_lines = List[String]()
            self.totals()
        self.version += 1

    def totals(mut self):
        """The selected column's sum and count of values over every row (edits included)."""
        var col = self.grid.cur_col
        self.no_sum = False
        if self.col_job:  # (the column before it: cancelled, kept until its thread stops: it reads the GPU copy)
            var old = self.col_job.take()
            old.cancel()
            self.col_orphans.append(old^)
        if col < 0 or not self.has_table or self.frame.kind(col) == TEXT:
            self.sum = 0
            self.count = self.frame.rows()
            self.column_stats()
            return
        if self.big():  # (a column job: the status bar and the inspector fill in when it lands; the window stays live)
            self.col_job = column_job(self.frame, col, self.inspector_open)
            self.col_started = now_ns()
            self.stats = List[Tuple[String, String]]()
            self.stats_key = ""
            if self.trace:
                print("JOB: start column " + self.frame.name(col))
            return
        try:
            var r = self.frame.totals(col)
            self.sum = r.sums[0]
            self.count = r.present[0]  # (empty cells aren't averaged)
            self.milliseconds = r.milliseconds
            self.ran_gpu = r.on_gpu
        except e:
            self.sum = 0
            self.count = 0
            self.no_sum = True
            self.message = "Couldn't total " + self.frame.name(col) + ": " + String(e)
        self.column_stats()

    def column_stats(mut self):
        """The inspector's cards for the selected column: Mean and Median of a number, Empty and Distinct of any but words
        (the engine's, recomputed only when the column or its numbers change)."""
        var col = self.grid.cur_col
        if col < 0 or not self.has_table or self.frame.kind(col) == TEXT or not self.inspector_open:
            self.stats = List[Tuple[String, String]]()
            self.stats_key = ""  # (the inspector closed: nothing to show; computed again when it opens)
            return
        var key = String(col) + "/" + String(self.frame.rows()) + "/" + String(self.frame.edits()) + "/" + String(self.frame.format_of(col).style)
        if key == self.stats_key:
            return
        self.stats_key = key
        var mean = String("—")
        var empty = String("—")
        try:  # (the column's own totals: the status bar's may be a block's, goal 25 M4)
            var r = self.frame.totals(col)
            mean = self.frame.format_average(col, r.sums[0], r.present[0])
            empty = grouped(self.frame.rows() - r.present[0])
        except:
            try:  # (the numbers are too large for their sum: it has no mean, and as many empty cells as it has)
                empty = grouped(self.frame.rows() - self.frame.present(col)[0])
            except:
                pass
        var out = List[Tuple[String, String]]()
        if self.adds_up(col):
            out.append(("Mean", mean))
            var median = String("—")  # (a streamed file: median and distinct read every row group, so they wait for a tile)
            try:
                if self.frame.scan:
                    raise Error("streamed")
                var m = self.frame.median(col)
                if m[1]:
                    median = self.frame.format_median(col, m[0])
            except:
                pass
            out.append(("Median", median))
        out.append(("Empty", empty))
        var distinct = String("—")
        try:
            if self.frame.scan:
                raise Error("streamed")
            distinct = grouped(self.frame.distinct(col))
        except:
            pass
        out.append(("Distinct", distinct))
        self.stats = out^

    def column_format(self) -> ColumnFormat:
        return self.frame.format_of(self.grid.cur_col) if self.grid.cur_col >= 0 else ColumnFormat.auto()

    def set_format(mut self, var f: ColumnFormat):
        if self.grid.cur_col < 0:
            return
        self.frame.change_format(self.grid.cur_col, f)  # (Undo takes it back)
        self.grid.redraw()
        if self.grid.cur_row >= 0:
            self.select_cell(self.grid.cur_row, self.grid.cur_col)
        self.message = self.frame.name(self.grid.cur_col) + ": " + f.summary() + " (the whole column)"
        self.version += 1

    def uses(self, c: Int) -> String:
        """What reads column c and would break without it: a chart, a pivot, a Report tile or its filter ("" none)."""
        if c < 0:
            return ""
        for o in self.objects:
            if o.source != "":  # (a table card's: its columns aren't the sheet's)
                continue
            if o.value == c or o.group == c or o.across == c or (o.kind == OBJ_CHART and (o.only_col == c or o.num_col == c)):
                return "a chart" if o.kind == OBJ_CHART else "a pivot"
        for t in self.tiles:
            if t.col == c or (t.kind == TILE_CHART and (t.group == c or t.chart.only_col == c or t.chart.num_col == c)):
                return "a Report tile"
        if self.filter.col == c:
            return "the Report's filter"
        return ""

    # ---------- cell formats ----------

    def style_target(mut self) -> Tuple[Int, Int]:
        """What a format tool changes: the selected cell (column, row), or (column, -1) when a whole column is
        selected; (-1, -1) and a message when nothing is."""
        if self.grid.cur_col < 0:
            self.message = "Select a cell, or a column by its header, then format it"
            self.version += 1
            return (-1, -1)
        return (self.grid.cur_col, self.grid.cur_row)

    def restyle(mut self, mask: Int, value: Int):
        var at = self.style_target()
        if at[0] < 0:
            return
        if self.grid.has_block():  # every cell of the block, one Undo step
            if self.grid.block_size(self.frame) > BLOCK_CAP:
                self.message = "That block has " + grouped(self.grid.block_size(self.frame)) + " cells: format up to " + grouped(BLOCK_CAP) + " at a time, or a whole column by its header"
                self.version += 1
                return
            var cells = self.block_cells()
            self.frame.restyle_cells(cells, mask, value)
            self.message = String(len(cells)) + " cells: " + self.frame.style_of(at[0], at[1]).words()
            self.grid.redraw()
            self.version += 1
            return
        self.frame.restyle(at[0], at[1], mask, value)
        self.after_style(at[0], at[1])

    def block_cells(self) -> List[Tuple[Int, Int]]:
        """The selected block's cells as (column, row), row by row (a single cell when there's no block)."""
        var out = List[Tuple[Int, Int]]()
        var b = self.grid.block(self.frame)
        if b[0] < 0:
            return out^
        for i in range(b[0], b[1] + 1):
            var row = self.grid.shown_row(i, self.frame)
            if row < 0 or not self.frame.grid_alive(row):
                continue
            for c in range(b[2], b[3] + 1):
                out.append((c, row))
        return out^

    def copy_block(mut self):
        """Edit > Copy: the cell or block as tab-separated text (cells as shown), onto the clipboard."""
        if self.grid.block_size(self.frame) > BLOCK_CAP:
            self.message = "That block has " + grouped(self.grid.block_size(self.frame)) + " cells: copy up to " + grouped(BLOCK_CAP) + " at a time"
            self.version += 1
            return
        var b = self.grid.block(self.frame)
        if b[0] < 0:
            self.message = "Select a cell or a block of cells to copy"
            self.version += 1
            return
        var text = String("")
        var lines = 0
        for i in range(b[0], b[1] + 1):
            var row = self.grid.shown_row(i, self.frame)
            if row < 0 or not self.frame.grid_alive(row):
                continue
            if lines > 0:
                text += "\n"
            for c in range(b[2], b[3] + 1):
                if c > b[2]:
                    text += "\t"
                text += self.frame.display(c, row)
            lines += 1
        self.clip_text = text
        self.clip_version += 1
        self.message = "Copied " + String(lines * (b[3] - b[2] + 1)) + " cells"
        self.version += 1

    def block_status(self) -> List[String]:
        """The block's figures for the status bar: Cells (its size), Count (non-empty), Sum and Average (its numbers),
        each number column totalled exactly at its own scale. Over BLOCK_CAP cells only its size (reading millions of
        cells one by one would stall the window; a Report tile totals whole columns on the engine)."""
        var out = List[String]()
        var size = self.grid.block_size(self.frame)
        if size > BLOCK_CAP:
            out.append("Cells " + grouped(size))
            out.append("Too many cells to total here (over " + grouped(BLOCK_CAP) + "): a Report tile totals whole columns")
            return out^
        var b = self.grid.block(self.frame)
        var cells = 0
        var filled = 0
        var numbers = 0
        var sums = List[Int64]()  # per column of the block, at its own scale
        for _ in range(b[2], b[3] + 1):
            sums.append(0)
        for i in range(b[0], b[1] + 1):
            var row = self.grid.shown_row(i, self.frame)
            if row < 0 or not self.frame.grid_alive(row):
                continue
            for c in range(b[2], b[3] + 1):
                cells += 1
                if self.frame.is_null(c, row):
                    continue
                filled += 1
                if self.frame.kind(c) == INT or self.frame.kind(c) == DECIMAL:
                    numbers += 1
                    sums[c - b[2]] += self.frame.value(c, row)
        out.append("Cells " + grouped(cells))
        out.append("Count " + grouped(filled))
        if numbers > 0:
            var scale = -1  # (none seen yet)
            var exact = True  # one scale: the total stays an exact integer
            var total = 0.0
            for c in range(b[2], b[3] + 1):
                if self.frame.kind(c) == INT or self.frame.kind(c) == DECIMAL:
                    var sc = self.frame.scale(c)
                    if scale >= 0 and sc != scale:
                        exact = False
                    scale = max(scale, sc)
                    total += Float64(sums[c - b[2]]) / Float64(pow10(sc))
            var one = Int64(0)
            for c in range(b[2], b[3] + 1):
                if self.frame.kind(c) == INT or self.frame.kind(c) == DECIMAL:
                    one += sums[c - b[2]]
            var sum_text = (("-" if one < 0 else "") + numfixed(one, scale, 2, True)) if exact else money2(total)
            out.append("Sum " + sum_text)
            out.append("Average " + money2(total / Float64(numbers)))
        return out^

    def after_style(mut self, col: Int, row: Int):
        var words = self.frame.style_of(col, row).words()
        if row >= 0:
            self.message = self.frame.name(col) + " on row " + grouped(row + 1) + ": " + words
        else:
            self.message = "Column " + self.frame.name(col) + ": " + words + " (the whole column)"
        self.grid.redraw()
        self.version += 1

    # ---------- events ----------

    def write_cell(mut self, text: String):
        if self.grid.editing and self.grid.cur_row >= 0 and self.grid.cur_col >= 0:
            try:
                var col = self.grid.cur_col
                var row = self.grid.cur_row
                var before = self.frame.display(col, row)
                self.frame.set_text(col, row, text)
                self.message = self.frame.name(col) + " on row " + grouped(row + 1) + ": " + before + " → " + self.frame.display(col, row)
                self.grid.committed(self.frame)
                self.select_cell(self.grid.cur_row, self.grid.cur_col)
                if self.learn.label != "" and self.frame.name(col) == self.learn.label:  # (a label changed: count, and learn again)
                    self.labels_changed()
            except e:
                self.edit_text = text
                self.message = String(e) + " (fix it and press Enter)"
        self.version += 1

    # ---------- Learn from my labels (mojoui.learn, goal 68) ----------

    def learn_event(mut self, event: Event):
        var did = self.learn.update(event)
        if did == LP_ADD:
            try:
                var t = with_label_column(self.frame, self.learn.label)
                self.swap_table(t^, self.frame.columns(), max(self.grid.cur_row, 0))
                self.grid.reveal_cell(max(self.grid.cur_row, 0), self.frame.columns() - 1, self.frame)
                self.learn.count_labels(self.frame)
                self.message = "Added " + self.learn.label + ": type a label in a cell, or pick one in the Learn panel"
                if self.trace:
                    print("LEARN: column " + self.learn.label, flush=True)
            except e:
                self.learn.said = String(e)
                self.learn.label = ""
        elif did == LP_LEARN:
            self.learn_now()
        elif did == LP_PICK:
            var lc = self.frame.index(self.learn.label)
            var row = self.grid.cur_row
            if lc < 0 or row < 0:
                self.learn.said = "Select a row first (any cell of it), then pick its label"
                return
            try:
                self.frame.set_text(lc, row, self.learn.picked)
                self.message = self.learn.label + " on row " + grouped(row + 1) + ": " + self.learn.picked
                var next = min(row + 1, self.frame.rows() - 1)
                self.grid.select(next, lc)
                self.select_cell(next, lc)
                self.grid.redraw()
                self.labels_changed()
                if self.knows_episodes():  # (watch, label, watch the next)
                    self.follow_sheet_row()
            except e:
                self.learn.said = String(e)
        elif did == LP_ROWS:
            var lc = self.frame.index(self.learn.label)
            if lc < 0:
                self.learn.said = "Add a label column first (name it above)"
                return
            var wrote = 0
            for pair in label_rows(self.learn.rows_text):
                if 0 <= pair[0] < self.frame.rows():
                    try:
                        self.frame.set_text(lc, pair[0], pair[1])
                        wrote += 1
                    except e:
                        self.learn.said = String(e)
            self.learn.rows_text = ""
            self.message = "Labelled " + String(wrote) + " rows in " + self.learn.label
            self.grid.redraw()
            self.labels_changed()

    # ---------- a fleet of robot bags (mojoui.fleet, goal 68 M4) ----------

    def away(self) -> Bool:
        """The person is at another machine than the app: the public copy, or a team's server."""
        return self.public or shared_away()  # (mojoui.shared: MOJOUI_PUBLIC=1 or OMX_SERVER=1, one definition)

    def open_app_link(mut self, link: String):
        """An omxplorer:// link: its dataset on the Hub, and the episode it names picked once the table is there."""
        try:
            var l = app_link(link, LINKS)
            self.open_fleet("hf://" + l.repo, l.episode)
        except e:
            self.message = "That link doesn't open: " + String(e)
        self.version += 1

    def open_typed(mut self):
        """Start's field: a dataset's link (hf://, its huggingface.co address, omxplorer://) or a folder or file here."""
        var text = String(self.link_text.strip())
        if text == "":
            return
        if self.away():  # (the field isn't on the page there; a crafted message opens nothing)
            self.message = "This copy doesn't open links or folders: use omxplorer on your own machine"
            self.version += 1
            return
        var path = local_path(text)
        if is_app_link(path, LINKS) or is_hub_link(path) or is_bag_path(path) or file_exists(path):
            self.open_path(path)
            return
        self.message = "Nothing opens there: a dataset is hf://owner/name or its huggingface.co address; a folder or a file is its full path on this machine"
        self.version += 1

    def pick_asked_episode(mut self):
        """The episode a link named, picked as a tap on its row would (its video and gripper show)."""
        var n = self.episode_asked
        self.episode_asked = -1
        var c = self.frame.index("episode")
        if n < 0 or c < 0:
            return
        for r in range(self.frame.rows()):
            if self.frame.plain_text(c, r) == String(n):
                self.grid.select(r, 0)
                self.grid.reveal_cell(r, 0, self.frame)
                self.select_cell(r, 0)
                self.follow_sheet_row()
                return
        self.message = "This dataset has no episode " + String(n)

    def open_fleet(mut self, path: String, episode: Int = -1):
        """Reads the fleet or dataset at `path` in a job; `episode` is picked once its table is there (-1: none)."""
        if self.away():  # (every way in ends here: reading a fleet costs the server hours, and its tables and videos are written beside the bags)
            self.message = "This copy doesn't open datasets from a link: use omxplorer on your own machine" if is_hub_link(path) else "This copy doesn't open bags: use omxplorer on the machine that has them"
            self.version += 1
            return
        var far = is_hub_link(path)
        var repo = String("")
        if far:
            try:
                repo = dataset_link(path).repo
            except e:
                self.message = "That link doesn't open: " + String(e)
                self.version += 1
                return
        if not far and not self.path_allowed(path):
            self.message = "That folder isn't part of this shared investigation"
            self.version += 1
            return
        if self.fleet_job:
            self.message = "Still reading " + self.fleet_path
            return
        self.fleet_path = path
        self.episode_asked = episode  # (this job's: a link refused above leaves the one being read its own)
        self.fleet_data = path if far or is_lerobot(path) else String("")
        self.fleet_far = "asking Hugging Face" if far else String("")
        self.message = "" if far else self.message
        self.fleet_t0 = now_ns()
        self.fleet_job = fleet_job(path)
        if far:
            self.say(Activity.running("Fetching " + repo, 0.0, "its table, no video"))
        elif self.fleet_data != "":
            self.say(Activity.running("Reading the episodes of " + file_name(path), 0.0, "its list of episodes, no video"))
        else:
            self.say(Activity.running("Reading the bags in " + file_name(path), 0.0, "every topic of every run"))
        if self.trace:
            print("FLEET: open " + path, flush=True)

    def poll_fleet(mut self):
        var state = self.fleet_job.value().poll()
        if state == JOB_RUNNING:
            var p = self.fleet_job.value().progress()
            var share = Float64(p.done) / Float64(p.total) if p.total > 0 else 0.0
            if self.fleet_far != "":  # (from the Hub: its steps are bytes)
                var said = megabytes(p.done) + " of " + megabytes(p.total) if p.total > 0 else String("asking Hugging Face")
                if said != self.fleet_far:
                    self.fleet_far = said
                    self.fleet_share = Int(min(share, 1.0) * 100)
                    self.version += 1
                self.island.progress(min(share, 1.0), said, self.font, now_ns())
                return
            self.island.progress(min(share, 1.0), String(Int(min(share, 1.0) * 100)) + ("% · reading episodes" if self.fleet_data != "" else "% · reading bags"), self.font, now_ns())
            return
        var job = self.fleet_job.take()
        try:
            var f = job.result()
            self.fleet_cams = f.cameras.copy()
            self.fleet_hero = f.hero
            self.fleet_problems = f.problems.copy()
            self.fleet_data = f.dataset
            self.fleet_far = ""
            self.fleet_fetched = f.fetched
            self.fleet_unread = f.unread.copy()
            for p in f.problems:
                print("FLEET: problem " + p, flush=True)
            if self.trace:
                print("FLEET: read " + String(f.runs) + (" episodes" if f.dataset != "" else " runs, " + String(len(f.cameras)) + " cameras") + " in " + fixed(f.ms / 1000.0, 1) + " s; story " + f.out, flush=True)
            if self.trace and f.fetched != "":
                print("FLEET: fetched " + f.fetched, flush=True)
            self.starter = Starter.read(f.out)
            self.start_story()
        except e:
            self.fleet_far = ""
            self.episode_asked = -1
            self.say(Activity.error("Couldn't read the dataset" if self.fleet_data != "" else "Couldn't read the bags", String(e)))
            self.message = String(e)
            if self.fleet_data == "":
                self.message += " (choose a folder of ROS 2 bags, folders holding .mcap or .db3 files, or a LeRobot dataset)"
            if self.trace:
                print("FLEET: failed " + String(e), flush=True)
        self.version += 1

    def stop_fleet(mut self):
        """Stop, on a dataset coming from the Hub: what was fetched stays, so the same link goes on from there."""
        if not self.fleet_job or self.fleet_far == "":
            return
        var job = self.fleet_job.take()
        job.cancel()
        _ = job.wait()  # (curl stops within milliseconds)
        self.message = "Stopped. Open " + self.fleet_path + " again to go on from there"
        self.say(Activity.error("Stopped", "what came is kept"))
        self.fleet_far = ""
        self.fleet_data = ""
        self.episode_asked = -1
        self.version += 1
        if self.trace:
            print("FLEET: stopped", flush=True)

    def dataset_title(self, root: String) -> String:
        """What a dataset's folder is called: its name on the Hub (it lies here under its commit), else the folder's."""
        var at = hub_file(root)
        return at.value().repo if at else file_name(root)

    def fleet_ready(mut self):
        """A fleet's story is open (its hero run's cameras are cards, each linked by time to the moments: a moment picked
        seeks every camera to it): the stops card offers Label and learn."""
        var opened = 0
        for c in self.fleet_cams:
            opened += 1 if c.run == self.fleet_hero else 0
        var k = self.tables.find("stops")
        if k >= 0:
            self.tables.cards[k].act_with("Label and learn", "sparkles", "label-stops", "Make the stops the sheet, label why some stopped, and Learn names the rest")
        self.unread = not_read(self.frame)
        var missing = not_read_words(self.unread, len(self.fleet_problems))
        if missing != "":
            self.message = missing + ": see why at the bottom right"
        if self.trace:
            for u in self.unread:
                print("FLEET: not read " + u.topic + " (" + u.reason + ") in " + ", ".join(u.runs), flush=True)
            print("FLEET: ready · " + String(opened) + " cameras of " + self.fleet_hero + " on the moments' cursor", flush=True)

    def is_dataset(self) -> Bool:
        """The story open is a LeRobot dataset's episodes."""
        return self.fleet_data != "" and self.starter.sheet == EPISODES_FILE and self.name == file_stem(EPISODES_FILE)

    def episodes_ready(mut self):
        """A dataset's episodes are the sheet: what of it isn't in them is said, as a fleet of bags says its topics."""
        self.unread = self.fleet_unread.copy()
        episode_formats(self.frame)
        self.grid.redraw()
        var missing = self.unread_words()
        self.message = "Pick a row to watch its episode" + (" · " + missing + ": see why at the bottom right" if missing != "" else String("")) + (" · " + self.fleet_fetched if self.fleet_fetched != "" else String(""))
        if self.trace:
            for u in self.unread:
                print("FLEET: not read " + u.topic + " (" + u.reason + ")", flush=True)
            print("FLEET: ready · " + String(self.frame.rows()) + " episodes of " + self.fleet_data, flush=True)
        self.pick_asked_episode()

    def unread_words(self) -> String:
        """"2 topics not read" while the fleet they are from is open ("": everything was read)."""
        if self.story.phase != STORY_READY or not (self.starter.sheet == "runs.csv" or self.is_dataset()):
            return ""
        return not_read_words(self.unread, len(self.fleet_problems), "feature" if self.is_dataset() else "topic")

    def unread_dialog(self) -> View:
        """What the fleet's bags hold that nothing here decoded: the topic, why, the runs; then the files that didn't read."""
        var rows = List[View]()
        for u in self.unread:
            if len(u.runs) == 0:  # (a dataset's feature: the whole dataset's)
                rows.append(VStack(Text(u.topic, HEADLINE), Text(u.reason, CAPTION), spacing=2).fill().align(START))
                continue
            var where = ", ".join(u.runs) if len(u.runs) <= 3 else u.runs[0] + ", " + u.runs[1] + " and " + String(len(u.runs) - 2) + " more runs"
            rows.append(VStack(HStack(Text(u.topic, HEADLINE), Spacer(), Text(u.reason, CAPTION).tone(TONE_WARN), spacing=10).fill().align(CENTER), Text(where, CAPTION), spacing=2).fill().align(START))
        for p in self.fleet_problems:
            rows.append(Text(p, CAPTION))
        var long = len(rows) > 6  # (a short list is as tall as it is; a long one scrolls)
        var listed = VStack(rows^, spacing=12).fill().align(START)
        if long:
            listed = Scroll(listed^, height=420).fill()
        return Dialog(self.unread_words(), VStack(
            Text("They are still in the dataset, but not in this table." if self.is_dataset() else "They are still in the bags, but not in these tables.", CAPTION),
            listed^,
            HStack(Spacer(), Button("Done", NOT_READ, PROMINENT), spacing=10).fill(), spacing=12).fill().align(START), on_close=NOT_READ, width=560)

    # ---------- a row handed back to Foxglove, Rerun or a dataloader (mojoui.handoff, robotics round 1) ----------

    def shown_card(self) -> Int:
        """The table card whose tab is open, or -1: the sheet's own table."""
        return self.active_table - 1 if 0 < self.active_table <= len(self.tables) else -1

    def knows_bags(self) -> Bool:
        """The table on screen says which bag its rows are from, and when."""
        if self.screen != SHEET or self.dest != DEST_DATA or self.tour_focused():
            return False
        var k = self.shown_card()
        return BagColumns(self.tables.cards[k].sheet).known() if k >= 0 else BagColumns(self.frame).known()

    def row_in_bag(self) -> Optional[BagMoment]:
        """The picked row's place in its bag, when it has one."""
        if not self.knows_bags():
            return None
        var k = self.shown_card()
        if k >= 0:
            ref c = self.tables.cards[k]
            return moment_at(c.sheet, BagColumns(c.sheet), c.grid.cur_row)
        return moment_at(self.frame, BagColumns(self.frame), self.grid.cur_row)

    # ---------- which episodes to keep (mojoui.episodelist, robotics round 2, L1) ----------

    def knows_episodes(self) -> Bool:
        """The table on screen lists a LeRobot dataset's episodes (the sheet, or an answer about them)."""
        if self.screen != SHEET or self.dest != DEST_DATA or self.tour_focused():
            return False
        var k = self.shown_card()
        if k >= 0:
            ref s = self.tables.cards[k].sheet
            return EpisodeColumns(s).known() and (self.is_dataset() or s.index("data_file") >= 0)
        return EpisodeColumns(self.frame).known() and (self.is_dataset() or self.frame.index("data_file") >= 0)

    def dataset_root(self) -> String:
        """The dataset the episodes on screen are from ("": the table doesn't say, or the person is at another machine: a table's cell
        there would have this one's folders looked through, and its own paths handed over)."""
        if self.away():
            return ""
        if self.is_dataset():
            return self.starter.source
        var k = self.shown_card()
        return self.root_in(self.tables.cards[k].sheet) if k >= 0 else self.root_in(self.frame)

    def root_in(self, s: Sheet) -> String:
        var c = s.index("data_file")
        for r in range(min(s.rows(), 100) if c >= 0 else 0):
            var f = self.confined(s.plain_text(c, r))
            if f != "":
                return dataset_of(f)
        return ""

    def label_episodes(mut self):
        """Label and learn on the episodes: a verdict column (keep, drop), and the Learn page open on it."""
        try:
            if self.frame.index(VERDICT) < 0:
                var t = with_label_column(self.frame, VERDICT, "task")  # (beside the words it is judged by, not past the file columns)
                self.swap_table(t^, self.frame.columns(), max(self.grid.cur_row, 0))
                for c in range(self.frame.index(VERDICT), self.frame.columns()):  # (the columns after it moved one along: their widths too)
                    self.grid.fit(c, self.frame, self.font, self.pal)
            self.learn.reset()
            self.learn.open = True
            self.inspector_open = True
            self.links_open = False
            self.story.inspector_open = False
            self.sidecar.dock = DOCK_BOTTOM  # (the video under the table, the Learn page beside it: both in sight)
            self.learn.name_text = VERDICT
            self.learn.label = VERDICT
            self.learn.picks = [KEEP, DROP]
            self.learn.count_labels(self.frame)
            var col = self.frame.index(VERDICT)
            self.grid.select(max(self.grid.cur_row, 0), col)
            self.grid.reveal_cell(max(self.grid.cur_row, 0), col, self.frame)
            self.select_cell(max(self.grid.cur_row, 0), col)
            self.follow_sheet_row()
            self.message = "Watch an episode, then pick keep or drop: the next one plays"
            if self.trace:
                print("LEARN: column " + VERDICT + " on " + String(self.frame.rows()) + " episodes", flush=True)
        except e:
            self.message = String(e)

    def episodes_off(mut self, m: Int):
        """The keep / drop list exported, or LeRobot's own command for it copied."""
        self.hand_open = False
        self.row_menu = ""
        self.version += 1
        if self.rows_job or not self.knows_episodes():
            self.message = "Still exporting the rows" if self.rows_job else "This table lists no dataset's episodes"
            return
        var k = self.shown_card()
        if k < 0 and EpisodeColumns(self.frame).label < 0:  # (an answer's rows are the drops; the whole dataset never is)
            self.message = "Nothing is marked yet: Label and learn, then " + KEEP + " or " + DROP + ". Or ask a question: its answer's rows are the ones to drop"
            return
        var root = dataset_folder(self.dataset_root())
        if m == COPY_LEROBOT and root == "":
            self.message = ("This copy doesn't write that command: use omxplorer on the machine that has the dataset" if self.away()
                            else "This table doesn't say which folder its dataset is in: open the dataset itself, then copy the command")
            return
        var order = self.shown_rows(self.tables.cards[k].grid, self.tables.cards[k].sheet) if k >= 0 else self.shown_rows(self.grid, self.frame)
        if m == COPY_LEROBOT:
            try:
                var gone: List[Int]
                if k >= 0:
                    gone = drops(listed(self.tables.cards[k].sheet, order, EpisodeColumns(self.tables.cards[k].sheet)))
                else:
                    gone = drops(listed(self.frame, order, EpisodeColumns(self.frame)))
                if len(gone) == 0:
                    self.message = "No episode is dropped yet: Label and learn, then write " + DROP + " on the ones to leave out"
                    return
                var line = delete_command(root, gone)
                if line != "":
                    self.clip_text = line
                    self.clip_version += 1
                    self.message = "Copied lerobot-edit-dataset without " + grouped(len(gone)) + (" episode" if len(gone) == 1 else " episodes") + ": it writes " + file_name(self.dataset_title(root)) + "_kept, and leaves " + self.dataset_title(root) + " as it is" + (" (LeRobot downloads the dataset first)" if hub_file(root) else "")
                    return
            except e:
                self.message = String(e)
                return
            self.copy_line = True  # (too long for one line: the export writes the file the command names)
        if k >= 0:
            self.rows_job = list_job(self.tables.cards[k].sheet, order, self.documents(), self.tables.sql_name_of(k), root, together=self.away())
        else:
            self.rows_job = list_job(self.frame, order, self.documents(), "episodes", root, together=self.away())
        self.say(Activity.running("Exporting the episodes", 0.0, "keep and drop"))

    def hand_off(mut self, m: Int):
        """Copies the picked row's line, or starts the rows' export."""
        self.hand_open = False
        self.row_menu = ""
        self.ctx_col = -1
        self.version += 1
        if m == EXPORT_ROWS:
            self.export_bag_rows()
            return
        var at = self.row_in_bag()
        if not at:
            self.message = "Pick a row that says which bag it is from"
            return
        var moment = in_file(at.value())
        var line = foxglove_line(moment) if m == COPY_FOXGLOVE else (rerun_line(moment) if m == COPY_RERUN else path_line(moment))
        if line == "":
            self.message = "That row's path isn't safe to paste: it wasn't copied"
            return
        self.clip_text = line
        self.clip_version += 1
        self.message = "Copied " + self.clip_text.replace("\t", "  ")

    def shown_rows(self, grid: DataGrid, sheet: Sheet) -> Optional[List[Int]]:
        """The rows a grid shows, in its order (None: all of them, as they come; an empty list when it shows none)."""
        if len(grid.order) > 0 or grid.shown_count(sheet) == 0:
            return grid.order.copy()
        return None

    def export_bag_rows(mut self):
        if self.rows_job or not self.knows_bags():
            self.message = "Still exporting the rows" if self.rows_job else "This table doesn't say which bags its rows are from"
            return
        var k = self.shown_card()
        var rows = self.tables.cards[k].sheet.rows() if k >= 0 else self.frame.rows()
        if self.public and rows > 1_000_000:
            self.message = "The web copy exports at most 1,000,000 rows: ask a question for fewer first"
            return
        var source = self.starter.source if self.starter.sheet == "runs.csv" else self.data_source  # (the fleet's folder, else the file)
        if k >= 0:
            ref c = self.tables.cards[k]
            var query = String("")
            for q in self.qb.queries:  # (an answer's rows: the question that made them)
                if q.result_table == c.name:
                    query = q.sql
            self.rows_job = export_job(c.sheet, self.shown_rows(c.grid, c.sheet), self.documents(), self.tables.sql_name_of(k), source, query, together=self.away())
        else:
            self.rows_job = export_job(self.frame, self.shown_rows(self.grid, self.frame), self.documents(), sql_name(self.name), source, "", together=self.away())
        self.say(Activity.running("Exporting rows", 0.0, grouped(rows) + " rows"))

    def poll_rows(mut self):
        if self.rows_job.value().poll() == JOB_RUNNING:
            return
        var job = self.rows_job.take()
        try:
            var r = job.result()
            if r.said != "":  # (episodes to keep and drop: mojoui.episodelist)
                self.message = "Exported " + r.said + ": " + file_name(r.path) + " and " + file_name(r.windows_path) + (", downloading as one file" if self.away() else " to your documents")
                if self.copy_line and r.line != "":
                    self.clip_text = r.line
                    self.clip_version += 1
                    self.message += " · the lerobot-edit-dataset command is copied"
                self.copy_line = False
                if self.away():
                    self.handover = r.folder
                self.say(Activity.done(file_name(r.path), r.said))
                if self.trace:
                    print("ROWS: exported " + r.path + " " + r.said + " in " + fixed(r.ms, 1) + " ms", flush=True)
                self.version += 1
                return
            var said = grouped(r.rows) + (" row" if r.rows == 1 else " rows")
            self.message = "Exported " + said + ": " + file_name(r.path) + " and " + file_name(r.windows_path) + (", downloading as one file" if self.away() else " to your documents")
            if r.windows < r.rows:
                self.message += " (" + grouped(r.rows - r.windows) + " that name no bag are in the table only)"
            if self.away():  # (both files, as one zip: the host zips a folder; a server's documents aren't the person's either)
                self.handover = r.folder
            self.say(Activity.done(file_name(r.path), said + " · " + grouped(r.windows) + " windows"))
            if self.trace:
                print("ROWS: exported " + r.path + " " + String(r.rows) + " rows, " + String(r.windows) + " windows in " + fixed(r.ms, 1) + " ms", flush=True)
        except e:
            self.copy_line = False
            self.message = "Couldn't export the rows: " + String(e)
            self.say(Activity.error("Couldn't export the rows", String(e)))
        self.version += 1

    def hand_items(self) -> List[View]:
        """The row's ways out as menu items (the Row menu, a right click): off on a table that doesn't know its bags, the
        copies off until a row that does is picked. A dataset's episodes have their own."""
        if self.knows_episodes():
            return [Item("Label and learn", LABEL_EPISODES, icon="sparkles", disabled=self.shown_card() >= 0), Separator(), Item("Copy LeRobot command", COPY_LEROBOT, icon="copy", disabled=self.away()),
                    Item("Export keep / drop list", EXPORT_EPISODES, icon="download", disabled=Bool(self.rows_job))]
        var row = Bool(self.row_in_bag())
        return [Item("Copy Foxglove command", COPY_FOXGLOVE, icon="copy", disabled=not row), Item("Copy Rerun command", COPY_RERUN, icon="copy", disabled=not row),
                Item("Copy path + t_ns", COPY_BAG_PATH, icon="copy", disabled=not row), Separator(),
                Item("Export rows", EXPORT_ROWS, icon="download", disabled=not self.knows_bags() or Bool(self.rows_job))]

    def hand_tools(self) -> List[View]:
        """The table's title bar gets Hand off when its rows know their bags, or are a dataset's episodes (and those, Label and learn)."""
        if self.knows_episodes():
            var out = List[View]()
            if self.shown_card() < 0:
                out.append(Button("Label and learn", LABEL_EPISODES, SUBTLE, icon="sparkles").tag("label-episodes").tooltip("Watch episodes and mark keep or drop; Learn names the rest"))
            out.append(Button("Hand off", HAND_OFF, SUBTLE, icon="share").tag("hand-off").tooltip("The episodes to keep and drop, for LeRobot or your own loader"))
            return out^
        if not self.knows_bags():
            return List[View]()
        return [Button("Hand off", HAND_OFF, SUBTLE, icon="share").tag("hand-off").tooltip("Copy the picked row's place in its bag for Foxglove or Rerun, or export the rows")]

    def hand_popover(self) -> View:
        """Hand off's popover: where the picked row is, a button for each line, and the rows' export."""
        if self.knows_episodes():
            var k = self.shown_card()
            var labelled = (EpisodeColumns(self.tables.cards[k].sheet) if k >= 0 else EpisodeColumns(self.frame)).label >= 0
            var items = List[View]()
            items.append(Text("Episodes to keep and drop", HEADLINE))
            items.append(Text("The rows on screen with a " + VERDICT + "." if labelled else ("Every row of this answer is a drop." if k >= 0 else "Nothing is marked yet: Label and learn, or ask a question and hand off its answer."), CAPTION).max_width(300))
            if not self.away():  # (it names the dataset's folder on this machine)
                items.append(Button("Copy LeRobot command", COPY_LEROBOT, SUBTLE, icon="copy").tag("copy-lerobot").tooltip("lerobot-edit-dataset: a new dataset without the dropped episodes, beside this one"))
            items.append(Button("Export keep / drop list", EXPORT_EPISODES, SUBTLE, icon="download").tag("export-episodes").tooltip("episode_index and label as Parquet and CSV, in your documents"))
            return Popover("hand-off", "Hand off", VStack(items^, spacing=6).align(START).width(320), on_close=HAND_OFF)
        var at = self.row_in_bag()
        var items = List[View]()
        if at:
            ref m = at.value()
            items.append(Text((m.run if m.run != "" else file_name(m.file)) + (" at +" + m.into + " s" if m.into != "" else String("")), HEADLINE).tag("hand-off-row"))
            items.append(Text(file_name(m.file) + " · t_ns " + String(m.start_ns), CAPTION))
            items.append(Button("Copy Foxglove command", COPY_FOXGLOVE, SUBTLE, icon="copy").tag("copy-foxglove").tooltip("foxglove-studio with this split file, and the time as a comment"))
            items.append(Button("Copy Rerun command", COPY_RERUN, SUBTLE, icon="copy").tag("copy-rerun").tooltip("rerun with this split file, and the time as a comment"))
            items.append(Button("Copy path + t_ns", COPY_BAG_PATH, SUBTLE, icon="copy").tag("copy-path-t-ns").tooltip("The file and the time in nanoseconds, with a tab between"))
        else:
            items.append(Text("Pick a row to copy its place in the bag.", CAPTION))
        items.append(Divider().fill())
        items.append(Button("Export rows", EXPORT_ROWS, SUBTLE, icon="download").tag("export-rows").tooltip("The rows on screen as Parquet, with a windows.json for a dataloader, in your documents"))
        return Popover("hand-off", "Hand off", VStack(items^, spacing=6).align(START).width(320), on_close=HAND_OFF)

    def stops_to_sheet(mut self, k: Int):
        """The stops card becomes the sheet (the runs a card in its place), with a label column `cause` and the Learn
        page open: label why some robots stopped, press Learn."""
        try:
            var stops = self.tables.cards[k].sheet.frame.bake()
            var runs = self.frame.frame.bake()
            var runs_name = self.name
            var x = self.tables.cards[k].x
            var y = self.tables.cards[k].y
            var w = self.tables.cards[k].w
            var h = self.tables.cards[k].h
            self.tables.remove(k)
            _ = self.tables.add(runs_name, Sheet(runs^.share(), False), x, y, w, h, self.font, self.pal)
            self.swap_table(stops^, 0, 0)
            self.name = "stops"
            self.sheet_name = "stops"
            self.learn.reset()
            self.learn.open = True
            self.inspector_open = True
            self.story.inspector_open = False
            self.learn.name_text = "cause"
            self.learn.label = "cause"
            var t = with_label_column(self.frame, "cause")
            self.swap_table(t^, self.frame.columns(), 0)
            self.grid.reveal_cell(0, self.frame.columns() - 1, self.frame)  # (the column to label, on screen)
            self.learn.count_labels(self.frame)
            self.message = "The stops are the sheet: label why some robots stopped in cause, then Learn"
            if self.trace:
                print("FLEET: stops are the sheet (" + String(self.frame.rows()) + " rows)", flush=True)
        except e:
            self.message = String(e)

    # ---------- Add a model (mojoui.addmodel, goal 68) ----------

    def addm_event(mut self, did: Int):
        if did == AM_ANSWER:
            self.answer_here()
        elif did == AM_RUN:
            self.run_on_all()
        elif did == AM_RAN:
            try:
                if self.addm.run_what == "texts":
                    if self.name != self.addm_sheet or self.frame.index(self.addm_col_name) != self.addm_col or self.addm_row >= self.frame.rows():
                        self.addm.fail("The sheet changed while it ran: run it again on " + self.addm_sheet)
                        return
                    var t = self.addm.text_table(self.frame, self.addm_col, self.addm_row)
                    self.swap_table(t^, self.frame.columns(), self.addm_row)
                else:
                    var t = self.addm.video_table()
                    var name = self.addm.name + "_frames"
                    var sheet = Sheet(t^.share(), False)
                    var w = self.card_width(sheet.columns())
                    var at = self.tables.find(name)
                    var spot = self.free_place(w, 320) if at < 0 else (self.tables.cards[at].x, self.tables.cards[at].y)
                    var k = self.tables.add(name, sheet^, spot[0], spot[1], w, 320, self.font, self.pal)
                    self.reveal_table(k)
                self.message = self.addm.ran_said
                if self.trace:
                    print("MODEL: " + self.addm.ran_said, flush=True)
            except e:
                self.addm.fail(String(e))

    def video_here(self) -> Int:
        """The video card being looked at (the first one on the sheet)."""
        for k in range(len(self.media.cards)):
            if self.media.cards[k].kind == OBJ_VIDEO and self.media.cards[k].player:
                return k
        return -1

    def text_column(self) -> Int:
        if 0 <= self.grid.cur_col < self.frame.columns() and self.frame.kind(self.grid.cur_col) == TEXT:
            return self.grid.cur_col
        var best = -1  # (else the text column with the most words a value: a task's words, not an id)
        var most = -1.0
        for c in range(self.frame.columns()):
            if self.frame.kind(c) != TEXT:
                continue
            var words = 0
            var n = min(self.frame.rows(), 200)
            for r in range(n):
                words += len(self.frame.plain_text(c, r).split(" "))
            var avg = Float64(words) / Float64(max(n, 1))
            if avg > most:
                most = avg
                best = c
        return best

    def answer_here(mut self):
        """The new model's first answer: on the row (a table's model, a text model) or the frame (a picture model) you're on."""
        var kind = self.addm.kind
        if kind == "tabular":
            if not self.has_table:
                self.addm.needs("Open a table: it answers on the row you're on")
                return
            self.addm.answer_table(self.frame, max(self.grid.cur_row, 0))
        elif kind == "embed-text":
            var col = self.text_column()
            if not self.has_table or col < 0:
                self.addm.needs("Open a table with a text column: it answers on the row you're on")
                return
            self.addm_col = col
            self.addm_row = max(self.grid.cur_row, 0)
            self.addm.answer_text(self.frame, col, self.addm_row)
        else:
            var k = self.video_here()
            if k < 0:
                self.addm.needs("Open a video (Insert › Video, or a bag's camera): it answers on the frame you're looking at")
                return
            try:
                var t = self.media.cards[k].player.value().state.t()
                var v = VideoSource(self.media.cards[k].path)
                v.seek(t)
                var px = v.next()
                self.addm.answer_picture(px^, v.width, v.height, "the frame at " + fixed(t, 1) + " s of " + self.media.cards[k].title(), v.frames)
            except e:
                self.addm.needs("Couldn't read that frame: " + String(e))
        self.version += 1

    def run_on_all(mut self):
        var kind = self.addm.kind
        if kind == "tabular":
            try:
                var t = self.addm.run_table(self.frame)
                self.swap_table(t^, self.frame.columns(), max(self.grid.cur_row, 0))
                for c in range(self.frame.columns() - 2, self.frame.columns()):
                    self.grid.fit(c, self.frame, self.font, self.pal)
                self.message = self.addm.ran_said
                if self.trace:
                    print("MODEL: " + self.addm.ran_said, flush=True)
            except e:
                self.addm.fail(String(e))
        elif kind == "embed-text":
            if self.addm_col >= 0:
                self.addm_col_name = self.frame.name(self.addm_col)
                self.addm_sheet = self.name
                self.addm.start_texts(self.frame, self.addm_col)
        else:
            var k = self.video_here()
            if k >= 0:
                self.addm.start_video(self.media.cards[k].path, 1)

    def labels_changed(mut self):
        """A label written: count them (the chips, "n labelled"), and once it has learned, learn again."""
        self.learn.count_labels(self.frame)
        if self.learn.learned_once:
            self.learn_now()

    def learn_now(mut self):
        var t0 = now_ns()
        try:
            var l = learn_sheet(self.frame, self.learn.label)
            self.learn.learned(l)
            var col = self.grid.cur_col
            var row = max(self.grid.cur_row, 0)
            self.swap_table(l.take_table(), col, row)
            for c in range(self.frame.columns() - 2, self.frame.columns()):  # (the learned columns fit their words and title)
                self.grid.fit(c, self.frame, self.font, self.pal)
            self.grid.reveal_cell(max(self.grid.cur_row, 0), self.frame.columns() - 1, self.frame)  # (what it filled, on screen)
            self.learn.ms = Float64(now_ns() - t0) / 1e6
            self.message = "Learned: " + self.learn.rule
            if self.trace:
                print("LEARN: " + self.learn.rule + " | held " + String(self.learn.held.right) + "/" + String(self.learn.held.tried)
                      + " | " + String(self.frame.rows()) + " rows | " + String(Int(self.learn.ms)) + " ms", flush=True)
        except e:
            self.learn.said = String(e)
            self.message = String(e)

    def swap_table(mut self, var t: Table, col: Int, row: Int):
        """The sheet's table replaced by t (the same columns, maybe more) where it stood: scroll, widths, selection kept."""
        var top = self.grid.top
        var left = self.grid.left
        var widths = self.grid.widths.copy()
        try:
            self.use_table(Sheet(t^.share()))
        except e:
            self.message = String(e)
            return
        self.seen_edits = self.frame.edits()
        if self.is_dataset():
            episode_formats(self.frame)
            self.unread = self.fleet_unread.copy()  # (still what the dataset holds and this table doesn't)
        self.grid = DataGrid()
        self.grid.prepare(self.frame, self.font, self.pal)
        for c in range(self.frame.stored()):
            if c < len(widths) and c < len(self.grid.widths) and widths[c] > 0:
                self.grid.widths[c] = widths[c]
            elif self.frame.kind(c) == TEXT:
                self.grid.fit(c, self.frame, self.font, self.pal)
        self.grid.top = top
        self.grid.left = left
        var c2 = min(max(col, 0), self.frame.columns() - 1)
        var r2 = min(max(row, 0), self.frame.rows() - 1)
        self.grid.select(r2, c2)
        self.select_cell(r2, c2)
        self.refresh()

    def update(mut self, event: Event):
        self.handle(event)
        if self.has_table and self.frame.edits() != self.seen_edits:  # the table changed (any way): every object and tile again
            self.refresh()
        if self.screen == SHEET:
            self.follow_sources()  # (a table card changed, was replaced or closed: its pivots too)
        self.retile()  # (the Board's cards back into their tiles: one added, closed, or resized by its own work)
        self.mark_plays()
        self.island.still = environment("MOJOUI_REDUCE_MOTION") != ""
        var rest = self.rest_face()
        if rest.lead != self.island.rest.lead or rest.text != self.island.rest.text:
            self.island.set_rest(rest^, self.font, now_ns())
            self.island_v += 1

    def big(self) -> Bool:
        """A table big enough that its queries run in the background (the window stays live meanwhile); OMX_BIG_ROWS
        moves the line (checks run the background paths on small files with it)."""
        var line = BIG_ROWS
        var asked = environment("OMX_BIG_ROWS")
        if asked != "":
            try:
                line = Int(asked)
            except:
                pass
        return self.has_table and self.frame.rows() >= line

    def rest_face(self) -> Activity:
        """The island at rest: the document and where its queries run (nothing before there's a document)."""
        var device = (self.frame.device_name + " · ready") if self.frame.device else String("CPU")
        if self.screen == ROBOT_SCREEN:  # (no sheet here: the robot pool's device, where its search runs)
            return Activity.idle(self.robot.device_words(), "")
        if self.screen != SHEET or not self.has_table:
            return Activity.idle(device, "")
        return Activity.idle(self.sheet_name, grouped(self.frame.rows()) + " rows · " + device)

    def say(mut self, var a: Activity, undo: Int = NO_MSG):
        """Something for the island to show now (and, when it's done or undoable, for Recent)."""
        if a.kind != ISLAND_RUNNING:
            self.ops.append((a.lead, a.text, undo))
            if len(self.ops) > 40:
                _ = self.ops.pop(0)
        self.island_undo = undo
        self.island.show(a^, self.font, now_ns())
        self.island_v += 1

    def timed(mut self, ms: Float64):
        self.timings.append(ms)
        if len(self.timings) > 12:
            _ = self.timings.pop(0)

    def device_words(self, on_gpu: Bool) -> String:
        return self.frame.device_name if on_gpu and self.frame.device else String("CPU")

    def ask_chart(mut self, cref: Int, spec: SheetObject):
        """Chart `cref`'s numbers from a background job (the island shows it running; poll_jobs puts them in)."""
        self.charts.ask(cref, spec, self.frame)
        if self.trace:
            print("JOB: start chart" + String(cref) + " " + object_title(spec, self.frame))
        if self.charts.cref == cref:
            self.say(Activity.running(capital(object_title(spec, self.frame)), 0.0, "starting"))

    def drop_jobs(mut self):
        """Every background job on the current table stopped and forgotten, waiting until each has really stopped (the
        table and its GPU copy are about to be given back; a cancel is seen between blocks of rows)."""
        self.charts.forget(wait=True)
        if self.log_index_job:  # (a log's key index reads a snapshot of its table: stopped before any table goes)
            var ij = self.log_index_job.take()
            ij.cancel()
            _ = ij.wait()
        self.pending_slice = None
        self.stop_watching()
        self.held = List[Tuple[Int, SheetObject]]()
        if self.col_job:
            self.col_job.value().cancel()
            _ = self.col_job.value().wait()
            self.col_job = None
        while len(self.col_orphans) > 0:
            var old = self.col_orphans.pop()
            _ = old.wait()
        self.stop_opening()  # (a file still being read would land over the document opened since)
        if self.trace:
            print("JOB: dropped every job")  # (nothing of the old table lands after this line)

    def stop_opening(mut self):
        """A file still being read: cancelled, and forgotten once its thread has stopped."""
        if self.opening:
            self.opening.value().cancel()
            _ = self.opening.value().wait()
            self.opening = None
            self.opening_path = ""
        if self.opening_doc:
            self.opening_doc.value().cancel()
            _ = self.opening_doc.value().wait()
            self.opening_doc = None
            self.opening_path = ""

    def hold(mut self, cref: Int):
        """Chart `cref` keeps showing what it shows now (faded) until its new numbers land (the first hold wins: a second
        change while it waits still moves from the picture on screen)."""
        for h in self.held:
            if h[0] == cref:
                return
        if 0 <= cref < len(self.objects):
            self.held.append((cref, self.objects[cref].copy()))

    def held_of(self, cref: Int) -> Optional[SheetObject]:
        for h in self.held:
            if h[0] == cref:
                return h[1].copy()
        return None

    def can_publish(self) -> Bool:
        """The desktop app only: in a browser the request would leave from the server, to wherever a visitor says."""
        return not self.public and not self.has_allowed_paths and environment("MOJOUI_PY_HOSTED") == ""

    def open_publish(mut self):
        """File > Publish to server…: what's published is the file Save writes, so it saves first."""
        if not self.can_publish():
            return
        var before = self.doc_path
        self.doc_path = ""
        self.update(Event(SAVE, "", 0))
        if self.doc_path == "":  # (it couldn't save: the message says why)
            self.doc_path = before
            return
        self.pub.begin(self.doc_path, file_stem(self.doc_path))
        self.version += 1

    def take_link(mut self):
        if self.pub.copied != "":
            self.clip_text = self.pub.copied
            self.clip_version += 1
            self.pub.copied = ""
            self.message = "Share link copied"

    def let_go(mut self, cref: Int):
        var kept = List[Tuple[Int, SheetObject]]()
        for h in self.held:
            if h[0] != cref:
                kept.append(h.copy())
        self.held = kept^

    def poll_jobs(mut self):
        """When a job's end wakes the UI (JOBS_WAKE), and at the island's frames while work runs (hosts without the wake
        find it there): landed charts move to their numbers, the column's figures arrive, the table work lands, the
        island follows (progress, then the time it took)."""
        self.take_table_work()
        self.take_recipe()
        if self.fleet_job:
            self.poll_fleet()
        if self.rows_job:
            self.poll_rows()
        self.take_watched()
        if self.pub.poll():
            self.take_link()
            self.version += 1
        if self.robot.busy() or (self.screen == ROBOT_SCREEN and self.robot.playing()):  # (off its screen, a playing clip draws nothing)
            if self.robot.poll(now_ns(), self.robot_w()):
                self.version += 1
        if self.addm.busy():  # (Add a model: its download, loading or run moves on; Python's threads report)
            self.addm_event(self.addm.poll())
            self.version += 1
        self.poll_documents()
        self.poll_pack()
        if self.poll_media():  # (a video's probe or frame that landed: on frames too, for hosts without the wake, D-1264)
            self.version += 1
        if self.opening:
            var state = self.opening.value().poll()
            if state == JOB_RUNNING:
                var p = self.opening.value().progress()
                var share = Float64(p.done) / Float64(p.total) if p.total > 0 else 0.0
                self.island.progress(min(share, 1.0), String(Int(min(share, 1.0) * 100)) + "%", self.font, now_ns())
            else:
                var job = self.opening.take()
                var path = self.opening_path
                try:
                    var o = job.result()
                    var ms = o.milliseconds
                    self.imported(path, o.take_import(), o.take_sheet(), o.take_shapes())
                    self.timed(ms)
                    if self.trace:
                        print("JOB: landed open " + file_name(path) + " " + fixed(ms, 1) + " ms")
                    self.say(Activity.done(file_name(path), grouped(self.frame.rows()) + " rows ready · " + fixed(ms / 1000.0, 1) + " s"))
                except e:
                    self.message = String(e)
                    self.say(Activity.error("Couldn't open " + file_name(path), String(e)))
                self.version += 1
        if self.opening_doc and self.opening_doc.value().poll() != JOB_RUNNING:
            var job = self.opening_doc.take()
            var path = self.opening_path
            try:
                var doc = job.result()
                self.document_landed(path, doc)
                self.say(Activity.done(file_name(path), grouped(self.frame.rows()) + " rows ready"))
            except e:
                self.message = String(e)
                self.say(Activity.error("Couldn't open " + file_name(path), String(e)))
            self.version += 1
        var shown = self.video.progress(self.media)  # (mojoui.videocard: the card's percent follows; the island says it)
        if shown[0] >= 0:
            self.island.progress(shown[0], shown[1], self.font, now_ns())
            self.version += 1
        var analysed = self.video.take_analysis(self.media)
        if analysed:
            self.analysis_landed(analysed.take())
        var reel = self.video.take_reel(self.media)
        if reel:
            self.reel_landed(reel.take())
        if self.video.problem != "":
            self.say(Activity.error("Couldn't finish", self.video.problem))
            self.message = self.video.problem
            self.video.problem = ""
            self.version += 1
        if self.comparing and self.comparing.value().poll() != JOB_RUNNING:
            var job = self.comparing.take()
            try:
                self.compare_landed(job.result())
            except e:
                self.say(Activity.error("Couldn't compare", String(e)))
                self.version += 1
        if len(self.col_orphans) > 0:
            var kept = List[Job[ColumnFigures]]()
            while len(self.col_orphans) > 0:
                var job = self.col_orphans.pop()
                if not stopped(job):
                    kept.append(job^)
            self.col_orphans = kept^
        var was = self.charts.cref
        while True:
            var got = self.charts.poll(self.frame)
            if self.charts.failed >= 0:  # (its old picture goes too: the chart shows what it has, and the island why)
                var pivot = self.charts.failed < len(self.objects) and self.objects[self.charts.failed].kind == OBJ_PIVOT
                self.let_go(self.charts.failed)
                self.say(Activity.error("Couldn't compute the " + ("pivot" if pivot else "chart"), self.charts.failure))
                self.version += 1
                continue
            if not got:
                break
            var cref = got.value()[0]
            var done = got.value()[1].copy()
            if 0 <= cref < len(self.objects):
                var obj = self.objects[cref].copy()
                var shown = self.held_of(cref)
                var before = shown.value().copy() if shown else obj.copy()
                self.let_go(cref)
                take_numbers(obj, done)
                if obj.kind == OBJ_CHART:
                    start_move(obj, before)  # (the bars move from what they showed to the answer)
                var chosen_now = False
                if obj.kind == OBJ_PIVOT:  # (its table and columns change with its numbers, not before them)
                    chosen_now = len(before.labels) == 0 or obj.source != done.source or obj.value != done.value or obj.group != done.group or obj.across != done.across
                    obj.source = done.source
                    obj.value = done.value
                    obj.group = done.group
                    obj.across = done.across
                self.objects[cref] = obj^
                if chosen_now:  # (inserted or chosen, not an edit's recount: as tall as its rows)
                    self.fit_pivot(cref)
                    self.message = "Pivot: " + object_title(self.objects[cref], self.frame)
                self.timed(done.milliseconds)
                var took = fixed(shown_ms(done.milliseconds) / 1000.0, 2) + " s on " + self.device_words(self.charts.landed_gpu)
                if self.trace:
                    print("JOB: landed chart" + String(cref) + " " + fixed(done.milliseconds, 1) + " ms")
                    print("CHART: chart" + String(cref) + "\n" + chart_text(self.objects[cref], self.frame).replace("\t", " | "))
                if not self.charts.running() and len(self.charts.waiting) == 0:  # (a cancelled thread still stopping isn't more work)
                    self.say(Activity.done(capital(object_title(self.objects[cref], self.frame)), took))
            self.version += 1
        if self.charts.running():
            if self.charts.cref != was:
                self.say(Activity.running(capital(object_title(self.charts.spec, self.frame)), 0.0, "starting"))
            var secs = self.charts.seconds()
            var speed = pace(self.charts.rows_done(), secs)
            self.island.progress(self.charts.share(), String(Int(self.charts.share() * 100)) + "% · " + (speed if speed != "" else fixed(secs, 1) + " s"), self.font, now_ns())
        if self.col_job:
            var state = self.col_job.value().poll()
            if state != JOB_RUNNING:
                var job = self.col_job.take()
                if state == JOB_DONE:
                    try:
                        var f = job.result()
                        if f.col == self.grid.cur_col:
                            self.sum = f.sum
                            self.count = f.present
                            self.no_sum = f.no_sum != ""
                            if self.no_sum:
                                self.message = "Couldn't total " + self.frame.name(f.col) + ": " + f.no_sum
                            self.milliseconds = f.milliseconds
                            self.ran_gpu = f.on_gpu
                            self.stats = self.figures_cards(f)
                            self.timed(f.milliseconds)
                            if self.trace:
                                print("JOB: landed column " + self.frame.name(f.col) + " " + fixed(f.milliseconds, 1) + " ms")
                    except e:
                        self.message = "Couldn't total: " + String(e)
                elif state == JOB_FAILED:  # (as a small table's: the counts it had were another column's)
                    self.sum = 0
                    self.count = 0
                    self.no_sum = True
                    try:
                        _ = job.result()
                    except e:
                        self.message = "Couldn't total " + self.frame.name(self.grid.cur_col) + ": " + String(e)
                self.version += 1

    def adds_up(self, col: Int) -> Bool:
        """A number column: it has a mean and a median. Words, days, times and yes/no only have counts."""
        var kind = self.frame.kind(col)
        return kind != TEXT and kind != BOOL and not is_dated(kind)

    def figures_cards(self, f: ColumnFigures) -> List[Tuple[String, String]]:
        """The inspector's cards from a column job's figures."""
        var out = List[Tuple[String, String]]()
        if self.adds_up(f.col):
            out.append(("Mean", self.frame.format_average(f.col, f.sum, f.present) if f.no_sum == "" else String("—")))
            out.append(("Median", self.frame.format_median(f.col, Int64(f.median)) if f.has_median else String("—")))
        out.append(("Empty", grouped(self.frame.rows() - f.present)))
        out.append(("Distinct", grouped(f.distinct) if f.distinct >= 0 else String("—")))
        return out^

    def handle(mut self, event: Event):
        var m = event.message
        if self.story.owns(m):
            var act = self.story.update(event, self.starter)
            if act == SP_ACT_START:
                self.start_story()
            elif act == SP_ACT_TOGGLE:
                self.inspector_open = self.story.inspector_open
                if self.story.inspector_open:
                    self.links_open = False
                    self.learn.open = False
                self.retile()
            elif act == SP_ACT_STEP or act == SP_ACT_RESTART:
                self.apply_tour_step()
            elif act == SP_ACT_SKIP or act == SP_ACT_EXPLORE:
                self.exit_tour()
            elif act == SP_ACT_LOOK:
                self.look_panel()
                self.retile()
            elif act == SP_ACT_DOWNLOAD:
                if self.starter.download_url != "":
                    self.sys.open_url(self.starter.download_url)
            elif act == SP_ACT_LINK:
                if self.starter.link_url != "":
                    self.sys.open_url(self.starter.link_url)
            elif act == SP_ACT_QUESTION:
                self.run_question(self.story.asked_question)
            self.version += 1
            return
        if m == BUDGET_TICK:
            if self.work.check_budget():
                self.message = self.work.problem
                self.question_failed(self.work.problem.copy())
                self.say(Activity.error("Stopped", self.work.problem))
                self.version += 1
            return
        if m == FLEET_STOP:
            self.stop_fleet()
            return
        if m == FLEET_PICK:
            self.open_fleet(event.text)
            self.version += 1
            return
        if m == ADD_MODEL_OPEN:
            self.addm.open = not self.addm.open
            self.version += 1
            return
        if self.addm.owns(m):
            self.addm_event(self.addm.update(event))
            self.version += 1
            return
        if m == LEARN_TOGGLE:
            self.learn.open = not self.learn.open
            self.inspector_open = self.learn.open  # (Learn again closes the panel: goal 76)
            if self.learn.open:
                self.links_open = False
                self.story.inspector_open = False
                self.learn.count_labels(self.frame)
            self.retile()
            self.version += 1
            return
        if self.learn.owns(m):
            self.learn_event(event)
            self.version += 1
            return
        if m == LINKS_TOGGLE or m == TOGGLE_INSPECTOR:
            self.story.inspector_open = False
            self.learn.open = False
        if self.editor and self.editor.value().owns(m):  # (the editor over the window: its own messages)
            _ = self.editor.value().update(event)
            self.feed.poll(self.editor.value())
            if self.editor.value().closed:
                self.editor = None
                if self.trace:
                    print("EDITOR: done", flush=True)
                self.version += 1
            return
        if self.links.owns(event.message):
            self.know_tables()  # (a typed link is checked against its tables' columns)
        if self.links.update(event):  # (the Links panel: Unlink, an offset, a link typed)
            self.resolve_links()
            if self.links.problem != "":
                self.message = self.links.problem
                if self.trace:
                    print("LINKS: problem " + self.links.problem, flush=True)
            if self.trace and m - LINKS_MSG == LINKS_ADD and self.links.problem == "" and len(self.links) > 0:  # (LINKS_ADD: the link typed)
                print("LINK: " + self.links.items[len(self.links) - 1].label() + " (typed)", flush=True)
            if self.trace and (m - LINKS_MSG == LINKS_DRAFT or LINKS_PICK <= m - LINKS_MSG < LINKS_MESSAGES or m - LINKS_MSG == LINKS_ADD):
                var offers = List[String]()  # (what the chips under the field offer now: goal 73's proof reads it)
                for c in self.links.complete(self.links.draft):
                    offers.append(c.label)
                print("LINKS: draft '" + self.links.draft + "' offers [" + " | ".join(offers) + "]", flush=True)
            self.sync_lanes()
            self.version += 1
            return
        if self.ld.update(event):  # (the link panel: Link, Cancel, a column picked)
            if self.ld.confirmed:
                self.make_link()
            self.version += 1
            return
        if m == HOLD:  # (a card held still: the peek; let go: it settles back)
            if event.text == "hold" and not self.ld.busy() and not self.tour_focused():
                var cards = self.drop_cards()
                for c in cards:
                    if c.index == event.number:
                        self.peek.show(c.name, cards, self.links)
                if self.peek.open:
                    print(self.peek.line(), flush=True)
                    self.message = self.peek.say()
            elif event.text == "release":
                self.peek.close()
            self.version += 1
            return
        if m == PEEK_FRAME:
            _ = self.peek.step(event.number)
            if self.peek.settled:
                print("PEEK: done", flush=True)
                self.message = ""
            self.version += 1
            return
        if m == LINKS_TOGGLE:
            self.links_open = not self.links_open
            self.inspector_open = self.links_open  # (Links again closes the panel: goal 76)
            self.retile()
            self.version += 1
            return
        if m == DOCK_CLOSE:
            self.close_panels()
            self.version += 1
            return
        if m >= RIBBON_TAB and m < RIBBON_TAB + 3:
            self.set_dest(m - RIBBON_TAB)
            return
        if m == RIBBON_PIN:
            self.ribbon_pinned = not self.ribbon_pinned
            write_setting(APP, "ribbon", "pinned" if self.ribbon_pinned else "unpinned")
            self.version += 1
            return
        if m == DEST_TAB:
            self.set_dest(event.number)
            return
        if m >= DATA_TAB and m < DATA_TAB + 32:
            var idx = m - DATA_TAB
            if idx == 0 and self.active_table == 0 and self.renaming < 0:
                self.renaming = 0
            elif idx == 0 or idx - 1 < len(self.tables):
                self.active_table = idx
                self.renaming = -1
                self.picking = 0
            self.version += 1
            return
        if m == SIDECAR_TOGGLE:
            if not self.has_sidecar_content():
                self.message = "Sidecar opens when a video, telemetry track, document, or chart is loaded"
            else:
                self.sidecar.toggle()
                if self.sidecar.dock == DOCK_RIGHT:
                    self.inspector_open = False
            self.version += 1
            return
        if m == SIDECAR_FLIP:
            self.sidecar.flip_dock()
            if self.sidecar.dock == DOCK_RIGHT:
                self.inspector_open = False
            self.version += 1
            return
        if m == SIDECAR_CLOSE:
            self.sidecar.close()
            self.version += 1
            return
        if m == SIDECAR_RESIZE:
            if self.sidecar.handle_resize(event, self.win_w, self.win_h):
                self.version += 1
            return
        if m >= SIDECAR_TAB and m < SIDECAR_TAB + 4:
            var idx = m - SIDECAR_TAB
            var tab_ids = List[Int]()
            if len(self.media) > 0 or len(self.tracks) > 0:
                tab_ids.append(SC_VIDEO)
            if len(self.docs) > 0:
                tab_ids.append(SC_DOCS)
            if len(self.objects) > 0:
                tab_ids.append(SC_CHARTS)
            if 0 <= idx < len(tab_ids):
                self.sidecar.tab = tab_ids[idx]
            self.version += 1
            return
        if m == COPY_FOXGLOVE or m == COPY_RERUN or m == COPY_BAG_PATH or m == EXPORT_ROWS:
            self.hand_off(m)
            return
        if m == LABEL_EPISODES:
            self.label_episodes()
            self.version += 1
            return
        if m == COPY_LEROBOT or m == EXPORT_EPISODES:
            self.episodes_off(m)
            return
        if m == HAND_OFF:
            self.hand_open = not self.hand_open and (self.knows_bags() or self.knows_episodes())
            self.version += 1
            return
        if m == NOT_READ:
            self.unread_open = not self.unread_open
            self.version += 1
            return
        if m == ROW_MENU_CLOSE:
            self.row_menu = ""
            self.version += 1
            return
        if m == MARK_ROW:
            self.toggle_mark()
            return
        if m == NEXT_MARKED:
            self.jump_next_marked()
            return
        if m == PREV_MARKED:
            self.jump_prev_marked()
            return
        if m == TOGGLE_PLAY:
            _ = self.toggle_sidecar_playback()
            return
        if m == REPORT_SOURCE:
            if 0 <= event.number <= len(self.tables):
                self.report_source = event.number
                self.report_col = 0
            self.version += 1
            return
        if m >= QB_MSG and m < QB_MSG + QB_MESSAGES:
            var qm = m - QB_MSG
            if qm >= QB_SELECT and qm < QB_NEW:
                self.qb.select(qm - QB_SELECT)
            elif qm == QB_NEW:
                var tbl = sql_name(self.name) if self.name != "" else String("data")
                self.qb.add(tbl)
            elif qm == QB_NAME:
                if 0 <= self.qb.active < len(self.qb.queries):
                    self.qb.queries[self.qb.active].name = event.text
                return
            elif qm == QB_SQL:
                if 0 <= self.qb.active < len(self.qb.queries):
                    self.qb.queries[self.qb.active].sql = event.text
                return
            elif qm == QB_ASK:
                if 0 <= self.qb.active < len(self.qb.queries):
                    self.qb.queries[self.qb.active].ask = event.text
                return
            elif qm == QB_RUN:
                if 0 <= self.qb.active < len(self.qb.queries):
                    ref q = self.qb.queries[self.qb.active]
                    self.query_name = q.name
                    self.query_text = q.sql
                    self.query_ask = q.ask
                    self.run_query()
                    return
            elif qm == QB_PROMOTE:
                if 0 <= self.qb.active < len(self.qb.queries):
                    var rname = self.qb.queries[self.qb.active].result_table
                    var j = self.tables.find(rname) if rname != "" else -1
                    if j >= 0:
                        self.active_table = j + 1
                        self.set_dest(DEST_DATA)
                        self.message = "Opened " + rname + " as a Data tab"
                        return
                    self.message = "Run the query first before opening as a tab"
            elif qm == QB_SNAPSHOT:
                if 0 <= self.qb.active < len(self.qb.queries):
                    var rname = self.qb.queries[self.qb.active].result_table
                    var j = self.tables.find(rname) if rname != "" else -1
                    if j >= 0:
                        var snap_name = rname + "_snap"
                        try:
                            var snap_sheet = self.tables.query("SELECT * FROM " + self.tables.sql_name_of(j), "", self.frame)
                            var spot = self.free_place(640, 320)
                            var k = self.tables.add(snap_name, snap_sheet^, spot[0], spot[1], 640, 320, self.font, self.pal)
                            self.tables.cards[k].note = "Snapshot of " + rname
                            self.active_table = k + 1
                            self.set_dest(DEST_DATA)
                            self.message = "Created snapshot tab " + snap_name
                        except e:
                            self.message = "Couldn't snapshot: " + String(e)
                        return
                    self.message = "Run the query first to take a snapshot"
            elif qm == QB_TO_REPORT:
                if 0 <= self.qb.active < len(self.qb.queries):
                    var rname = self.qb.queries[self.qb.active].result_table
                    var j = self.tables.find(rname) if rname != "" else -1
                    if j >= 0:
                        self.report_source = j + 1
                        self.report_col = 0
                        self.set_dest(DEST_REPORT)
                        self.message = "Report source set to " + rname
                        return
                    self.message = "Run the query first to send it to Report"
            elif qm == QB_DELETE:
                self.qb.remove_active()
            elif qm == QB_RESIZE_SIDE:
                if self.qb.handle_side_resize(event, self.win_w):
                    self.version += 1
                return
            elif qm == QB_RESIZE_SPLIT:
                if self.qb.handle_split_resize(event, self.board_h() + FX_H):
                    self.version += 1
                return
            self.version += 1
            return
        if event.number == KEY and event.text == "Escape" and self.inspector_open and not self.editing_at(m):
            # (an Escape a canvas took (a table card's grid, a document, a video, the sheet's own grid) with no cell being
            # edited anywhere, shown or scrolled out of sight: the docked panel closes, as the window's Escape item does where
            # no canvas has the keyboard; the canvas still gets the key below, review rounds 2 and 3, D-7623, D-7627)
            self.close_panels()
            self.message = "Panel closed"
            self.version += 1
        if self.tracks.update(event, self.font, self.pal):  # (a log's chart tapped or set: its video seeks; a column picked; close)
            if self.tracks.seek_card >= 0:
                var video = self.tracks.cards[self.tracks.seek_card].video
                self.seek_video(video, self.tracks.seek_to)
                _ = self.sync_time_tables(force=True)
            self.version += 1
            return
        if self.media.update(event):  # (a video card's play, pause, seek and frames; a card's close; its actions)
            if self.media.closed >= 0:
                self.message = ""
                self.analyze_card = -1
                self.reel_card = -1
                self.version += 1
            elif self.media.acted == ACT_ANALYZE:  # (the analyzer that fits starts at once; the popover offers the others, D-1701)
                var k = self.media.acted_card
                self.analyze_card = k
                if not self.video.busy() and self.video.found_path != self.media.cards[k].path:
                    self.start_analysis(k, self.default_analyzer(k))
                self.version += 1
            elif self.media.acted == ACT_REEL:
                self.open_reel(self.media.acted_card)
                self.version += 1
            elif self.media.acted == ACT_EDIT:
                self.open_editor(self.media.acted_card)
            else:
                var which = (event.message - self.media.msg_base) % CARD_MESSAGES
                var scrubbed = (
                    (which == PLAYER_SCRUB and (event.number != KEY or event.text != " "))
                    or (which == CARD_LANE and (event.number == PRESS or event.number == PAN or event.number == TAP))
                    or (which == PLAYER_VIDEO and event.number == KEY and (event.text == "ArrowLeft" or event.text == "ArrowRight"))
                )
                var toggled_pause = (
                    which == PLAYER_PAUSE
                    or (which == PLAYER_VIDEO and event.number == TAP)
                    or (which == PLAYER_SCRUB and event.number == KEY and event.text == " ")
                )
                _ = self.sync_time_tables(force=scrubbed, reveal=scrubbed or toggled_pause)
                self.version += 1
            return
        var dk = self.docs_of(m)
        if dk >= 0:  # (a folder of documents: its pages, its files, its fields, Read)
            self.docs_event(dk, event)
            return
        if self.tables.update(event, self.font, self.pal, self.documents()):  # (a table card's grid, Export CSV, close)
            if picks_table(event) and self.tables.closed < 0:
                for k in range(len(self.tables)):
                    if event.message == self.tables.msg(k):
                        self.source_card = self.tables.cards[k].name
            if self.tables.dragged >= 0:  # (a column's header carried out of its card: a link being made)
                self.column_dragged()
            elif self.tables.export_asked >= 0:  # (a card's Export CSV: written by a job, the message when it lands)
                if self.work.export(self.tables.cards[self.tables.export_asked].sheet, self.tables.export_path):
                    self.say(Activity.running("Exporting " + file_name(self.tables.export_path), 0.0, self.tables.cards[self.tables.export_asked].facts()))
                else:
                    self.message = self.work.problem
                    self.work.problem = ""
            elif self.tables.problem != "":
                self.say(Activity.error("Couldn't export", self.tables.problem))
            elif self.tables.acted >= 0:
                if self.tables.cards[self.tables.acted].action_tag == "export-pack":
                    self.pack_rows(self.tables.acted)
                elif self.tables.cards[self.tables.acted].action_tag == "label-stops":
                    self.stops_to_sheet(self.tables.acted)
                else:
                    self.write_plan(self.tables.acted)
            elif self.tables.selected >= 0:  # (a row picked, by hand or set by an agent: followed through the links)
                self.follow_row(self.tables.selected)
            if self.tables.menu_asked >= 0 and self.tables.menu_asked == self.shown_card() and (self.row_in_bag() or self.knows_episodes()):  # (a right click on a row that knows its bag)
                self.row_menu = self.tables.grid_tag(self.tables.menu_asked)
                self.row_menu_x = self.tables.menu_x
                self.row_menu_y = self.tables.menu_y
            self.version += 1
            return
        if m == GRID and picks_table(event):
            self.source_card = ""
        if m != CELL_COMMIT and m != CELL_CANCEL and m != GRID and self.grid.editing:
            self.grid.cancel_edit()
            self.version += 1
        if m == PICK_DOCS:
            self.inserting = 0
            if event.text != "" and not self.public:  # (no documents on the public copy: a crafted pick opens nothing, round 3)
                self.open_documents(event.text)
            return
        if m == PICK or (m >= RECENT and m < RECENT + 10):
            self.inserting = 0  # (Insert > Video…'s dialog picked its file)
            var path = event.text if m == PICK else (self.recent[m - RECENT] if m - RECENT < len(self.recent) else String(""))
            if path != "":
                self.open_path(path)
        elif m == LINK_TEXT:
            self.link_text = event.text
        elif m == LINK_OPEN:
            self.open_typed()
        elif m == SAMPLE:
            self.open_sample()
        elif m == BLANK:
            self.open_blank()
        elif m == CREATE:
            self.to_sheet()
        elif m == BACK:
            self.story.close()
            self.tour_seek_pending = -1.0
            self.screen = START_SCREEN
            self.version += 1
        elif m == ROBOT_PICK:
            self.open_robots(event.text)
        elif self.robot.owns(m):
            self.robot.handle(m, event.number, self.robot_w())
            self.version += 1
        elif m == IMPORT_COLUMN:
            self.import_col = event.number
            self.version += 1
        elif m == GRID and event.number == SECONDARY:  # a right click: the column's menu where it happened
            var col = self.grid.header_hit(event.x, event.y, self.frame)
            if col < 0:
                var rc = self.grid.cell_hit(event.x, event.y, self.frame)
                col = rc[1]
                if rc[0] >= 0 and rc[1] >= 0:
                    self.grid.select(rc[0], rc[1])
                    self.select_cell(rc[0], rc[1])
            self.ctx_col = col
            self.ctx_x = Int(event.x)
            self.ctx_y = Int(event.y)
            self.version += 1
        elif m == MENU_CLOSE:
            self.ctx_col = -1
            self.version += 1
        elif m == SETTINGS or m == SETTINGS_CLOSE:
            self.settings_open = m == SETTINGS
            self.version += 1
        elif m == ABOUT or m == ABOUT_CLOSE:
            self.about_open = m == ABOUT
            self.version += 1
        elif m == FX_HELP or m == HELP_CLOSE:
            self.help_open = m == FX_HELP and not self.help_open
            self.version += 1
        elif m == SKIN:
            if 0 <= event.number < 4:
                var all: List[Int] = [LIQUID, LEDGER, GRAPHITE, BLUEPRINT]
                self.skin = all[event.number]
                write_setting(APP, "skin", skin_name(self.skin))
                self.restyle()
            self.version += 1
        elif m == APPEARANCE:
            if 0 <= event.number < 3:
                self.appearance_mode = event.number
                write_setting(APP, "appearance", "light" if event.number == LIGHT else ("dark" if event.number == DARK else "system"))
                self.restyle()
            self.version += 1
        elif m == TIMINGS:
            self.show_timings = event.number == 1
            write_setting(APP, "timings", "yes" if self.show_timings else "no")
            self.version += 1
        elif m == KEEP_INSPECTOR:  # (only the saved choice: the panel open now stays as it is, review round 1)
            self.keep_panels = event.number == 1
            write_setting(APP, "panels", "open" if self.keep_panels else "closed")
            self.version += 1
        elif m == CANVAS_MODE:  # (tiled ↔ free: free keeps every card where the tiles left it; tiled lays them out afresh)
            self.free = event.number != 1
            write_setting(APP, "canvas", "free" if self.free else "tiled")
            self.fb.seen = self.card_tags()
            self.fb.zoom = 100
            self.board_tiles = BoardTiles(TILE_MIN_W, TILE_MIN_H)
            self.version += 1
        elif m == TOAST_CLOSE:
            self.toast = ""
            self.version += 1
        elif m == UNDO_SORT:
            self.grid.clear_order()
            self.toast = ""
            self.message = "Sort undone"
            self.say(Activity.done("Sort undone", ""))
            self.version += 1
        elif m == JOBS_WAKE:  # (a job ended or a decoder landed a frame: take it now, not at the next display frame)
            self.poll_jobs()
            if self.poll_media():
                self.version += 1
            if self.editor:
                self.feed.poll(self.editor.value())
        elif m == ISLAND_FRAME:
            self.poll_jobs()
            if self.island.tick(self.font, now_ns()):
                self.island_undo = NO_MSG
            self.island_v += 1
        elif m == ISLAND_TAP and event.number == TAP:
            var hit = self.island.hit(event.x, event.y, t=now_ns())
            if hit == HIT_ACTION and self.island.now.kind == ISLAND_UNDO and self.island_undo != NO_MSG:
                var undo = self.island_undo
                self.island_undo = NO_MSG
                self.handle(Event(undo, "", 0))
            elif hit == HIT_ACTION and self.island.now.kind == ISLAND_ERROR:
                self.island.seen(self.font, now_ns())
            elif hit != 0:
                self.panel_open = not self.panel_open
            self.island_v += 1
            self.version += 1
        elif m == PANEL_CLOSE:
            self.panel_open = False
            self.version += 1
        elif m == PREVIEW:  # (only scrolling: the preview selects and edits nothing)
            if event.number == PAN or event.number == ZOOM or event.number == PRESS or event.number == RELEASE:  # (browse: no selecting)
                _ = self.preview.handle(event, self.frame, self.font, self.pal)
        elif m == GRID and event.number == SET_TO:  # (an agent set the sheet's grid to a row: picked, as a tap on it would)
            try:
                var row = self.grid.shown_row(Int(atof(event.text) + 0.5) - 1, self.frame)
                if row >= 0:
                    self.grid.select(row, max(self.grid.cur_col, 0))
                    self.grid.reveal_cell(row, max(self.grid.cur_col, 0), self.frame)
                    self.select_cell(row, self.grid.cur_col)
                    if (row != self.followed_row or self.links.changed != self.followed_links) and len(self.links.for_card(self.name)) > 0:
                        self.followed_row = row
                        self.followed_links = self.links.changed
                        self.follow_selection(self.sheet_selection(), -1)
            except:
                pass
            self.version += 1
        elif m == GRID:
            if event.number == KEY and event.text == " " and not self.grid.editing and len(self.media) > 0:
                if self.toggle_sidecar_playback():
                    return
            var action = self.grid.handle(event, self.frame, self.font, self.pal)
            if self.free and (event.number == PRESS or event.number == TAP) and self.fb.focus != 0:  # (a click in the table: it takes the canvas's focus ring)
                self.fb.focus = 0
                self.version += 1
            if self.trace and action == GRID_SELECTED:
                print("CELL: row " + String(self.grid.cur_row + 1) + " column " + String(self.grid.cur_col), flush=True)
            if action == GRID_SELECTED or action == GRID_EDIT or action == GRID_READ_ONLY or action == GRID_COLUMN:
                var moved = self.grid.cur_row != self.followed_row or self.picked_video()
                self.select_cell(self.grid.cur_row, self.grid.cur_col)
                if (moved or self.links.changed != self.followed_links) and action == GRID_SELECTED and len(self.links.for_card(self.name)) > 0:  # (the sheet's row, followed through its links)
                    self.followed_row = self.grid.cur_row
                    self.followed_links = self.links.changed
                    self.follow_selection(self.sheet_selection(), -1)
                if action == GRID_EDIT:
                    self.message = "Editing " + self.frame.name(self.grid.cur_col) + " on row " + grouped(self.grid.cur_row + 1) + ": Enter writes it, Escape cancels"
                elif action == GRID_READ_ONLY:
                    self.message = self.frame.name(self.grid.cur_col) + " is a formula: edit the columns it uses"
                elif action == GRID_COLUMN:
                    self.message = "Column " + self.frame.name(self.grid.cur_col) + ": format it in the inspector, or Sort"
            elif action == GRID_TYPED:
                self.select_cell(self.grid.cur_row, self.grid.cur_col)
                self.edit_text = self.grid.typed
            elif action == GRID_CANCEL:
                self.select_cell(self.grid.cur_row, self.grid.cur_col)
                self.message = "Edit cancelled"
            elif action == GRID_COMMIT:
                var typed = String(self.grid.typed)
                self.write_cell(typed)
            elif action == GRID_CLEAR:
                try:
                    self.frame.set_text(self.grid.cur_col, self.grid.cur_row, "")
                    self.select_cell(self.grid.cur_row, self.grid.cur_col)
                except:
                    self.message = self.frame.name(self.grid.cur_col) + " can't be empty yet: type a value"
            if action != 0 and event.number != HOVER:  # (the pointer moving over links redraws only the grid: grid.version)
                self.version += 1
        elif m == CELL_COMMIT or m == FX_COMMIT:
            if m == FX_COMMIT and not self.grid.editing:
                self.grid.editing = True  # (the formula bar edits the selected cell)
            self.write_cell(event.text)
        elif m == CELL_CANCEL:
            self.grid.cancel_edit()
            self.select_cell(self.grid.cur_row, self.grid.cur_col)
            self.message = "Edit cancelled"
        elif m == INSP_TAB:
            self.insp_tab = event.number
            self.version += 1
        elif m == TOGGLE_INSPECTOR:
            self.inspector_open = not self.inspector_open or self.links_open  # (from the Links panel: the inspector's own)
            self.links_open = False
            self.column_stats()
            self.retile()
            self.version += 1
        elif m == FORMAT:
            var f = self.column_format()
            var kind = self.frame.kind(self.grid.cur_col) if self.grid.cur_col >= 0 else TEXT
            if is_dated(kind):
                f.style = AUTO if event.number == 0 else DATE_LONG + event.number - 1
            else:
                f.style = event.number
                if f.style == CURRENCY and f.decimals < 0:
                    f.decimals = 2
                if f.style == PERCENT and f.decimals < 0:
                    f.decimals = 1
            self.set_format(f^)
        elif (m == DECIMALS_LESS or m == DECIMALS_MORE) and (self.grid.cur_col < 0 or not (self.frame.kind(self.grid.cur_col) == INT or self.frame.kind(self.grid.cur_col) == DECIMAL)):
            self.message = "Decimal places apply to number columns"
            self.version += 1
        elif m == DECIMALS_LESS or m == DECIMALS_MORE:
            var f = self.column_format()
            if f.style == AUTO:
                f.style = NUMBER
            var now = f.decimals if f.decimals >= 0 else (self.frame.scale(self.grid.cur_col) if self.frame.kind(self.grid.cur_col) == DECIMAL else 0)
            f.decimals = max(0, min(6, now + (1 if m == DECIMALS_MORE else -1)))
            self.set_format(f^)
        elif m == THOUSANDS:
            var f = self.column_format()
            if f.style == AUTO:
                f.style = NUMBER
            f.thousands = event.number == 1
            self.set_format(f^)
        elif m == NEGATIVES:
            var f = self.column_format()
            if f.style == AUTO:
                f.style = NUMBER
            f.parens = event.number == 1
            self.set_format(f^)
        elif m == SYMBOL and 0 <= event.number < len(materialize[SYMBOLS]()):  # (a page's number is checked: goal 62's audit)
            var f = self.column_format()
            f.style = CURRENCY
            f.symbol = materialize[SYMBOLS]()[event.number]
            if f.decimals < 0:
                f.decimals = 2
            self.set_format(f^)
        elif m == COPY:
            self.copy_block()
        elif m == ADD_ROW:
            try:
                var row = self.frame.append()
                self.grid.select(row, max(self.grid.cur_col, 0))
                self.grid.keep_in_view(row, max(self.grid.cur_col, 0), self.frame)
                self.select_cell(row, max(self.grid.cur_col, 0))
                self.message = "Row " + grouped(row + 1) + " added: type to fill it"
            except e:
                self.message = String(e)
            self.version += 1
        elif m == NEW_FORMULA:
            self.formula_open = not self.formula_open
            self.version += 1
        elif m == FORMULA_SUBMIT:
            try:
                var c = self.frame.formula(event.text)
                self.grid.min_widths = List[Float64]()
                self.grid.prepare(self.frame, self.font, self.pal)
                self.grid.select(max(self.grid.cur_row, 0), c)
                self.grid.reveal_cell(max(self.grid.cur_row, 0), c, self.frame)
                self.select_cell(self.grid.cur_row, c)
                self.formula_open = False
                self.message = "New column " + self.frame.name(c) + " = " + event.text
            except e:
                self.message = String(e)
            self.version += 1
        elif m == SORT or m == SORT_ASC or m == SORT_DESC:
            var col = self.ctx_col if self.ctx_col >= 0 else self.grid.cur_col
            self.ctx_col = -1
            if col >= 0:
                var desc = (not self.grid.sort_desc) if self.grid.sort_col == col else self.frame.kind(col) != TEXT
                if m == SORT_ASC:
                    desc = False
                elif m == SORT_DESC:
                    desc = True
                try:
                    self.grid.set_order(self.frame.permutation(col, desc), col, desc)
                    self.message = "Sorted by " + self.frame.name(col) + (" (largest first)" if desc else "")
                    self.say(Activity.undo("Sorted by " + self.frame.name(col), "largest first" if desc else "smallest first"), UNDO_SORT)
                except e:
                    self.message = "Couldn't sort: " + String(e)
            self.version += 1
        elif m == FMT_NUMBER or m == FMT_CURRENCY or m == FMT_PERCENT:
            var col = self.ctx_col if self.ctx_col >= 0 else self.grid.cur_col
            self.ctx_col = -1
            if col >= 0 and self.frame.kind(col) != TEXT and not is_dated(self.frame.kind(col)):
                if col != self.grid.cur_col:  # (the context menu's column: select it, keeping a whole-column selection whole)
                    self.grid.select(max(self.grid.cur_row, 0), col)
                var f = self.frame.format_of(col)
                var style = NUMBER if m == FMT_NUMBER else (CURRENCY if m == FMT_CURRENCY else PERCENT)
                f.style = AUTO if f.style == style else style  # (chosen again: back to automatic)
                if f.style == CURRENCY and f.decimals < 0:
                    f.decimals = 2
                if f.style == PERCENT and f.decimals < 0:
                    f.decimals = 1
                self.set_format(f^)
            else:
                self.message = "Formats apply to number columns"
                self.version += 1
        elif m == SHOW_REPORT or m == SHOW_SHEET:
            self.set_dest(DEST_REPORT if m == SHOW_REPORT else DEST_DATA)
        elif m == SAVE:
            var folder = self.documents()
            var path = folder + "/" + (self.name if self.name != "" else "omxplorer") + ".omx"
            try:
                var tabs: List[String] = [self.sheet_name, self.report_name]
                var canvas = List[Int]()
                if self.free:  # (goal 78: the canvas's zoom and the table's place; each chart and pivot keeps its own)
                    canvas = [self.fb.zoom, self.table_x, self.table_y, self.table_w if self.table_w > 0 else self.sheet_width(), self.table_h(), 1 if self.table_touched else 0]
                var kept = List[SheetObject]()
                var kept_tiles = List[ReportTile]()
                var inv = Investigation()
                var data_dir = environment("OMX_DATA_DIR")
                var orig = self.data_source if self.data_source != "" else self.source
                if orig != "sample" and orig != "blank" and not orig.endswith(".omx"):
                    inv.source_ref = relativize_path(orig, data_dir)
                    inv.source_abs = "" if self.public else orig
                if self.ref_only_source != "" and self.frame.rows() == 0 and self.frame.edits() == 0:
                    inv.source_ref = self.ref_only_source
                    inv.ref_only = True
                else:
                    inv.ref_only = (inv.source_ref != "" and (self.frame.streamed() or self.frame.rows() > REF_TABLE_THRESHOLD) and self.frame.edits() == 0)
                inv.dest = self.dest
                inv.sidecar_mode = self.sidecar.dock
                inv.sidecar_tab = self.sidecar.tab
                inv.qb_active = self.qb.active
                var omitted = 0
                # Secondary tables (inline snapshot for small/query tables; data_dir ref for external files)
                for k in range(len(self.tables)):
                    ref c = self.tables.cards[k]
                    var sref = relativize_path(c.source, data_dir) if c.source != "" else String("")
                    var sabs = "" if self.public else c.source
                    var sql_txt = String("")
                    for q in self.qb.queries:
                        if q.result_table == c.name:
                            sql_txt = q.sql
                            break
                    var inl = serialize_inline_table(c.sheet) if c.sheet.rows() <= INLINE_MAX_ROWS else String("")
                    if inl == "" and sref == "" and sabs == "":
                        omitted += 1
                    inv.tables.append(SavedTableRef(c.name, sref, sabs, sql_txt, c.note, c.x, c.y, c.w, c.h, inl, c.old_answer))
                # Media cards + live playhead
                for k in range(len(self.media)):
                    ref c = self.media.cards[k]
                    var sref = relativize_path(c.path, data_dir)
                    var sabs = "" if self.public else c.path
                    if sref == "" and sabs == "":
                        omitted += 1
                    var play_t = c.player.value().state.t() if c.player else 0.0
                    inv.media.append(SavedMediaRef(c.name, sref, sabs, c.kind, c.x, c.y, c.w, c.h, play_t))
                # Document folders
                for k in range(len(self.docs)):
                    ref d = self.docs[k]
                    var sref = relativize_path(d.folder, data_dir)
                    var sabs = "" if self.public else d.folder
                    if sref == "" and sabs == "":
                        omitted += 1
                    inv.docs.append(SavedDocRef(d.name, sref, sabs, d.card.x, d.card.y, d.card.w, d.card.h, d.at, d.card.page))
                # Track cards
                for k in range(len(self.tracks)):
                    ref tr = self.tracks.cards[k]
                    var vref = relativize_path(tr.video, data_dir)
                    var tref = String("")
                    var ti = self.tables.named(tr.name)
                    if ti >= 0 and self.tables.cards[ti].source != "":
                        tref = relativize_path(self.tables.cards[ti].source, data_dir)
                    inv.tracks.append(SavedTrackRef(tr.name, tref, vref, tr.metric, tr.x, tr.y, tr.w, tr.h))
                # Links
                for l in self.links.items:
                    inv.links.append(SavedLink(l.kind, l.a.card, l.a.column, l.a.table, l.b.card, l.b.column, l.b.table,
                                               l.scale, l.offset, l.scale_y, l.offset_y, l.by))
                # QueryBook
                for q in self.qb.queries:
                    inv.queries.append(SavedQueryItem(q.name, q.sql, q.ask, q.result_table))
                # Primary vs card-sourced objects & report tiles
                for o in self.objects:
                    if o.source == "":
                        kept.append(o.copy())
                    else:
                        var ti = self.tables.named(o.source)
                        if ti >= 0:
                            ref sh = self.tables.cards[ti].sheet
                            var vn = o.source_names[0] if len(o.source_names) > 0 and o.source_names[0] != "" else (sh.name(o.value) if 0 <= o.value < sh.columns() else String(""))
                            var gn = o.source_names[1] if len(o.source_names) > 1 and o.source_names[1] != "" else (sh.name(o.group) if 0 <= o.group < sh.columns() else String(""))
                            var an = o.source_names[2] if len(o.source_names) > 2 else (sh.name(o.across) if 0 <= o.across < sh.columns() else String(""))
                            inv.card_objects.append(SavedCardObject(o.source, o.kind, o.x, o.y, o.w, o.h, vn, gn, an, o.style, o.combine, o.order, o.top, o.part))
                for t in self.tiles:
                    if t.source == "":
                        kept_tiles.append(t.copy())
                    else:
                        var ti = self.tables.named(t.source)
                        if ti >= 0:
                            ref sh = self.tables.cards[ti].sheet
                            var cn = sh.name(t.col) if 0 <= t.col < sh.columns() else String("")
                            var gn = sh.name(t.group) if 0 <= t.group < sh.columns() else String("")
                            inv.card_tiles.append(SavedCardTile(t.source, t.kind, cn, gn, t.chart.combine, t.chart.order, t.chart.top, t.chart.part))
                save_investigation(path, self.frame, inv, kept, kept_tiles, self.filter, tabs, canvas)
                self.doc_path = path
                remember(APP, path, self.recent)
                self.message = "Saved " + file_name(path) if self.public else "Saved " + path
                if omitted > 0:
                    self.message += " (" + String(omitted) + " large or local card" + ("s" if omitted != 1 else "") + " not embedded)"
                var waits = self.frame.waiting_words()
                if waits != "":
                    self.message += " · " + waits
                self.hand_over(path)
            except e:
                self.message = "Couldn't save: " + String(e)
            self.version += 1
        elif m == PUBLISH_OPEN:
            self.open_publish()
        elif self.pub.event(event):
            self.take_link()
            self.version += 1
        elif m == INSERT_PIVOT and self.pivot_source() != "" and len(self.objects) < MAX_OBJECTS:
            self.insert_card_pivot(self.pivot_source())
        elif m == INSERT_CHART or m == INSERT_PIVOT:
            var texts = self.groupings()
            if len(self.objects) >= MAX_OBJECTS:
                self.message = "A sheet holds up to " + String(MAX_OBJECTS) + " charts and pivots: remove one first"
            elif len(texts) == 0 or len(self.numbers()) == 0:
                self.message = "A chart needs a number column and a text column to group by"
            else:
                var value = self.grid.cur_col if self.grid.cur_col >= 0 and (self.frame.kind(self.grid.cur_col) == INT or self.frame.kind(self.grid.cur_col) == DECIMAL) else self.numbers()[0]
                var width = self.sheet_width()
                var w = 520 if m == INSERT_CHART else max(width - 520 - 16, 520)  # (a chart and a pivot side by side)
                var spot = free_spot(self.objects, self.table_y + (self.table_h_set if self.table_h_set > 0 else TABLE_H), width, w, 340)  # (below the table as it'll be once objects share the sheet, wherever it is)
                var obj = SheetObject.chart(value, texts[0], spot[0], spot[1], w, 340) if m == INSERT_CHART else SheetObject.pivot(value, texts[0], texts[1] if len(texts) > 1 else -1, spot[0], spot[1], w, 340)
                var problem = String("")
                var later = self.big()
                try:
                    if not later:
                        compute(obj, self.frame)
                except e:
                    problem = String(e)
                if later:
                    self.ask_chart(len(self.objects), obj)
                self.objects.append(obj^)
                self.sidecar_auto_open(SC_CHARTS)
                self.active = len(self.objects) - 1
                if m == INSERT_PIVOT and problem == "" and not later:
                    self.fit_pivot(self.active)
                if m == INSERT_CHART:
                    self.ask_here(self.active)  # (its sentence takes the ask field; no panel opens: inserting never does, goal 76)
                self.insp_tab = 2
                self.reveal = self.active + 1  # (child 0 is the table)
                self.reveal_count += 1
                if problem != "":  # (said, not replaced by the chart's timing)
                    self.message = "Couldn't compute the " + ("chart" if m == INSERT_CHART else "pivot") + ": " + problem
                else:
                    self.message = ("Chart: " if m == INSERT_CHART else "Pivot: ") + object_title(self.objects[self.active], self.frame) + " (" + fixed(shown_ms(self.objects[self.active].milliseconds), 1) + " ms on " + self.frame.last_device() + (", streamed from disk" if self.frame.streamed() else "") + ")"  # (once, when it lands: where it ran)
            self.version += 1
        elif m == INSERT_VIDEO or m == INSERT_IMAGE or m == INSERT_TABLE:
            self.inserting = OBJ_VIDEO if m == INSERT_VIDEO else (OBJ_IMAGE if m == INSERT_IMAGE else OBJ_TABLE)
            self.version += 1
        elif m == PICK_TABLE:
            self.inserting = 0
            self.analyze_card = -1  # (the rail's Table pressed: an open Analyze popover goes, as any press outside it)
            if event.text != "":
                if self.screen != SHEET:  # (from the Start screen: a blank sheet to put the table card on)
                    self.open_blank()
                self.add_table_file(event.text)
        elif m >= ANALYZE_WITH and m < ANALYZE_WITH + 10:
            var k = self.analyze_card
            self.analyze_card = -1
            var running = self.video.busy() and 0 <= k < len(self.media) and self.video.analyzing_path == self.media.cards[k].path and self.video.analyzing_which == m - ANALYZE_WITH
            if 0 <= k < len(self.media) and m - ANALYZE_WITH < len(analyzer_names()) and not running:  # (the one already running: it carries on)
                self.start_analysis(k, m - ANALYZE_WITH)
            self.version += 1
        elif m == ANALYZE_CLOSE:
            self.analyze_card = -1
            self.version += 1
        elif m == ANALYZE_LOG:  # (the log this video is in step with, picked in the Analyze popover)
            if 0 <= self.analyze_card < len(self.media) and 0 <= event.number < len(self.tracks):
                var path = self.media.cards[self.analyze_card].path
                for j in range(len(self.tracks)):
                    if self.tracks.cards[j].video == path:
                        self.tracks.cards[j].video = ""
                self.tracks.cards[event.number].video = path
                self.tracks.cards[event.number].note = "In step with " + file_name(path)
            self.version += 1
        elif m == COMPARE_OPEN:
            var pl = self.place_tables()
            if len(pl) < 2:  # (the ribbon's Compare is always there; the menu item was off until a second table came)
                self.message = "Compare needs two tables: insert another first (Insert ▸ Table)"
                self.version += 1
                return
            self.compare_open = True
            self.compare_a = 0
            self.compare_b = max(len(pl) - 1, 0)
            self.version += 1
        elif m == COMPARE_A:
            self.compare_a = max(event.number, 0)
            self.version += 1
        elif m == COMPARE_B:
            self.compare_b = max(event.number, 0)
            self.version += 1
        elif m == COMPARE_GO:
            self.run_compare()
        elif m == COMPARE_CLOSE:
            self.compare_open = False
            self.version += 1
        elif m == REEL_FLAG:
            self.reel_flag = max(event.number, 0)
            self.version += 1
        elif m == REEL_BLUR:
            self.reel_blur = event.number == 1
            self.version += 1
        elif m == REEL_CAPTION:
            self.reel_caption = max(event.number, 0)
            self.version += 1
        elif m == REEL_GO:
            self.start_reel()
        elif m == REEL_CLOSE:
            self.reel_card = -1
            self.version += 1
        elif m == QUERY_OPEN:
            self.set_dest(DEST_QUERIES)
        elif m == QUERY_TEXT:
            self.query_text = event.text
        elif m == ASK_TEXT:
            self.query_ask = event.text
        elif m == QUERY_NAME:
            self.query_name = event.text
        elif m == QUERY_RUN:
            self.run_query()
        elif m == QUERY_CLOSE:
            self.query_open = False
            self.version += 1
        elif m == SCRIPT_OPEN and not self.public:
            self.script.open = not self.script.open
            if self.script.open:
                if self.script.text == "":  # (a start: a statement over the sheet's own table)
                    self.script.set_text("rows = SELECT * FROM " + sql_name(self.name) + " LIMIT 100;")
                self.offer_script()
                self.script.said = ""
            self.version += 1
        elif self.script.owns(m):
            var did = self.script.update(event)
            if did == SP_RUN:
                self.run_script()
            elif did == SP_EXPORT:
                self.export_recipe()
            elif did == SP_OPEN:
                self.open_recipe()
            self.version += 1
        elif m == EXPORT_CSV:  # (written by a job: mojoui.tablejobs; the message comes when it lands)
            var path = export_path(self.documents(), sql_name(self.name), ".csv", "table")
            if self.work.export(self.frame, path):
                self.say(Activity.running("Exporting " + file_name(path), 0.0, grouped(self.frame.rows()) + " rows"))
            else:
                self.message = self.work.problem
                self.work.problem = ""
            self.version += 1
        elif m == INSERT_CLOSE:
            self.inserting = 0
            self.version += 1
        elif (m == MOVE or m == RESIZE) and self.free:  # (the free canvas, mojoui.freeboard: live drags, zoom, what shows)
            # (no board event ends a drag between its frames: a zoom mid-drag is the hosts' to handle, they restart the press from the
            # last frame they sent with FIRST_FRAME (review 3); a scroll's "view" or a card's "focus" leaves it as it is (review 2))
            if event.text == "zoom":
                self.fb.set_zoom(zoom_by(self.fb.zoom, event.zoom))
            elif event.text == "view":
                self.fb.view = TileRect(Int(event.x), Int(event.y), Int(event.dx), Int(event.dy))
                return
            elif event.text == "focus":  # (a card pressed: the keys act on it now, its ring shows)
                self.fb.focus = event.number
            else:
                var k = event.number
                var rects = self.card_rects()
                if 0 <= k < len(rects):
                    var rects_k_new = self.fb.on_drag(k, m == MOVE, event.y, event.dx, event.dy, rects)
                    rects[k] = rects_k_new^
                    if k == 0:
                        self.table_touched = True
                    if event.text != "live":
                        self.fb.end()
                    self.place_cards(rects, False)  # (no canvas version bumps on a drag: every grid and chart would draw again per frame)
                return
            self.version += 1  # (a zoom: the web draws its canvases again at the new density)
        elif m == MOVE or m == RESIZE:  # a card dragged by its title bar (dropped on another: they swap) or by its corner
            var tags = self.card_tags()
            var rects = self.card_rects()
            if m == RESIZE:  # (its edges follow the pointer: the cards beside it give way, mojoui.tiling)
                self.place_cards(self.board_tiles.resize(event.number, Int(event.dx), Int(event.dy), tags, rects))
            else:  # (where its middle was dropped: the card there trades places with it; anywhere else it goes back)
                self.place_cards(self.board_tiles.drop(event.number, Int(event.dx), Int(event.dy), tags, rects))
            self.version += 1
        elif m >= ARRANGE and m < ARRANGE + ACTS:  # the canvas's keys and zoom (mojoui.freeboard.arrange_menu, the ribbon's View ▸ Canvas)
            var act = m - ARRANGE
            if self.screen == SHEET and self.sheet_tab == 0:
                if self.free or act < ACT_MOVE or act >= ACT_TIDY:
                    var places = self.fb.act(act, self.card_rects(), self.sheet_width(), self.board_h(), TILE_MIN_W, TILE_MIN_H)
                    if not self.free and act == ACT_TIDY:  # (tiled already: the tiles laid out afresh)
                        self.board_tiles = BoardTiles(TILE_MIN_W, TILE_MIN_H)
                        self.retile()
                    else:
                        if act >= ACT_MOVE and act <= ACT_TIDY and (self.fb.focus == 0 or act == ACT_TIDY):
                            self.table_touched = True
                        self.place_cards(places)
                    if act < ACT_FILL and self.fb.focus >= 0:  # (the focused card into view; a filled one is the view already)
                        self.reveal = self.fb.focus
                        self.reveal_count += 1
                else:
                    self.message = "The keys move cards on the free canvas (Settings: untick “Tile the cards”)"
                if self.trace:
                    var tags = self.card_tags()
                    var rects = self.card_rects()
                    var f = self.fb.focus
                    print("ARRANGE: " + String(act) + " focus " + (tags[f] if 0 <= f < len(tags) else String("none")) + " zoom " + String(self.fb.zoom)
                          + (" " + String(rects[f]) if 0 <= f < len(rects) else ""), flush=True)
            self.version += 1
        elif m >= OBJ_TAP and m < OBJ_TAP + 100:
            var k = m - OBJ_TAP
            if k < len(self.objects) and event.number == TAP:
                var cv = chart_view(self.objects[k], self.frame)
                cv.size = self.chart_sizes[10 + k]
                if cv.tap(event.x, event.y, self.font, self.pal):
                    self.objects[k].selected = cv.selected
                    self.active = k
                    self.version += 1
            if k < len(self.objects) and event.number == TAP and self.objects[k].kind == OBJ_CHART:
                self.ask_here(k)
                self.version += 1
        elif m >= OBJ_CLOSE and m < OBJ_CLOSE + 100:
            var k = m - OBJ_CLOSE
            if k < len(self.objects):
                self.remove_object(k)
        elif m >= OBJ_PICK and m < OBJ_PICK + 100:
            if m - OBJ_PICK < len(self.objects):
                self.active = m - OBJ_PICK
                self.insp_tab = 2
                if self.objects[self.active].kind == OBJ_CHART:
                    self.ask_here(self.active)
                self.show_inspector()
                self.version += 1
        elif m == OBJ_SOURCE:
            if 0 <= self.active < len(self.objects) and self.objects[self.active].kind == OBJ_PIVOT:
                self.change_source(self.active, event.number)
        elif (m == OBJ_VALUE or m == OBJ_GROUP or m == OBJ_ACROSS) and 0 <= self.active < len(self.objects) and self.objects[self.active].kind == OBJ_PIVOT:
            self.change_columns(self.active, m, event.number)
        elif m == CHART_STYLE or m == OBJ_VALUE or m == OBJ_GROUP or m == OBJ_ACROSS:
            if 0 <= self.active < len(self.objects):
                ref o = self.objects[self.active]
                var nums = self.numbers()
                if m == CHART_STYLE:
                    o.style = CHART_LINE if event.number == 1 else CHART_BAR
                elif m == OBJ_VALUE and 0 <= event.number < len(nums):
                    o.value = nums[event.number]
                elif m == OBJ_GROUP and o.kind == OBJ_CHART:
                    _ = apply_choice(o, self.frame, SLOT_GROUP, event.number)
                o.selected = -1
                try:
                    compute(o, self.frame)
                    self.message = object_title(o, self.frame)
                except e:
                    self.message = "Couldn't compute: " + String(e)
                self.version += 1
        elif m == REPORT_COL:  # (every column: Distinct counts text too; the number tiles say so on a text column)
            var sidx = self.report_source_clamped()
            var max_c = self.frame.columns() if sidx == 0 else self.tables.cards[sidx - 1].sheet.columns()
            if 0 <= event.number < max_c:
                self.report_col = event.number
            self.version += 1
        elif m >= ADD_TILE and m <= ADD_TILE + TILE_LAST:
            var sidx = self.report_source_clamped()
            var src_name = self.report_source_name()
            var col = self.report_col
            if sidx > 0:
                ref sf = self.tables.cards[sidx - 1].sheet
                var texts = groupings_of(sf)
                var t = new_tile(m - ADD_TILE, col, texts[0] if len(texts) > 0 else -1, source=src_name)
                var number = col >= 0 and col < sf.columns() and (sf.kind(col) == INT or sf.kind(col) == DECIMAL or sf.kind(col) == FLOAT)
                if col < 0 or col >= sf.columns():
                    self.message = "A tile needs a column: pick one in Tiles of"
                elif not number and t.kind != TILE_DISTINCT and t.kind != TILE_COUNT:
                    self.message = materialize[TILE_NAMES]()[t.kind] + " needs a number column: " + sf.name(col) + " isn't one"
                elif len(self.tiles) >= MAX_OBJECTS:
                    self.message = "A report holds up to " + String(MAX_OBJECTS) + " tiles: remove one first"
                elif t.kind == TILE_CHART and len(texts) == 0:
                    self.message = "A chart tile needs a text column to group by"
                else:
                    try:
                        var empty_filter = ReportFilter(-1, 0)
                        compute_tile(t, sf, empty_filter)
                    except e:
                        self.message = "Couldn't compute: " + String(e)
                    var chart_tile = t.kind == TILE_CHART
                    self.tiles.append(t^)
                    if chart_tile:
                        self.ask_here(TILE_REF + len(self.tiles) - 1)
            else:
                var texts = self.groupings()
                var t = new_tile(m - ADD_TILE, col, texts[0] if len(texts) > 0 else -1)
                var number = col >= 0 and col < self.frame.columns() and (self.frame.kind(col) == INT or self.frame.kind(col) == DECIMAL)
                if col < 0 or col >= self.frame.columns():
                    self.message = "A tile needs a column: pick one in Tiles of"
                elif not number and t.kind != TILE_DISTINCT and t.kind != TILE_COUNT:
                    self.message = materialize[TILE_NAMES]()[t.kind] + " needs a number column: " + self.frame.name(col) + " isn't one (Distinct counts any column)"
                elif len(self.tiles) >= MAX_OBJECTS:
                    self.message = "A report holds up to " + String(MAX_OBJECTS) + " tiles: remove one first"
                elif t.kind == TILE_CHART and len(texts) == 0:
                    self.message = "A chart tile needs a text column to group by"
                else:
                    try:
                        compute_tile(t, self.frame, self.filter)
                    except e:
                        self.message = "Couldn't compute: " + String(e)
                    var chart_tile = t.kind == TILE_CHART
                    self.tiles.append(t^)
                    if chart_tile:
                        self.ask_here(TILE_REF + len(self.tiles) - 1)  # (no panel opens: goal 76)
            self.version += 1
        elif m >= TILE_CLOSE and m < TILE_CLOSE + 100:
            if m - TILE_CLOSE < len(self.tiles):
                _ = self.tiles.pop(m - TILE_CLOSE)
                self.chart_undo = List[Tuple[Int, Int, SheetObject]]()
                self.asking = -1
                self.version += 1
        elif m >= TILE_TAP and m < TILE_TAP + 100:
            var k = m - TILE_TAP
            if k < len(self.tiles) and event.number == TAP:
                var sj = self.tile_sheet_index(self.tiles[k].source)
                if sj != -2:
                    var cv = chart_view(self.tiles[k].chart, self.tables.cards[sj].sheet) if sj >= 0 else chart_view(self.tiles[k].chart, self.frame)
                    cv.size = self.chart_sizes[60 + k]
                    if cv.tap(event.x, event.y, self.font, self.pal):
                        self.tiles[k].chart.selected = cv.selected
                        self.version += 1
            if k < len(self.tiles) and event.number == TAP and self.tiles[k].kind == TILE_CHART:
                self.ask_here(TILE_REF + k)
                self.version += 1
        elif m >= WORD and m < WORD + (TILE_REF + MAX_OBJECTS) * 10:  # a chart's word: its choices open on it
            var cref = (m - WORD) // 10
            if self.has_chart(cref):
                self.word_ref = cref
                self.word_slot = (m - WORD) % 10
                self.ask_here(cref)
                self.show_inspector()  # (a tap on a chart's coloured word asks for its inspector, not Learn's or Story's: goal 76)
                if cref < TILE_REF:
                    self.active = cref  # (the inspector follows the chart being edited)
                    self.insp_tab = 2
            self.version += 1
        elif m >= CHOICE and m < CHOICE + 100:
            if self.word_ref >= 0 and self.has_chart(self.word_ref):
                var c = self.chart_of(self.word_ref)
                var sj = self.tile_sheet_index(self.tiles[self.word_ref - TILE_REF].source) if self.word_ref >= TILE_REF else -1
                if sj >= 0:
                    ref sf = self.tables.cards[sj].sheet
                    var was = chart_sentence(c, sf)
                    if apply_choice(c, sf, self.word_slot, m - CHOICE) and chart_sentence(c, sf) != was:
                        self.set_chart(self.word_ref, c^)
                else:
                    var was = chart_sentence(c, self.frame)
                    if apply_choice(c, self.frame, self.word_slot, m - CHOICE) and chart_sentence(c, self.frame) != was:  # (re-picking the current choice: no Undo step)
                        self.set_chart(self.word_ref, c^)
            self.word_ref = -1
            self.version += 1
        elif m == WORD_CLOSE:
            self.word_ref = -1
            self.version += 1
        elif m >= PAGE and m <= PAGE + 4:
            self.insp_page = m - PAGE
            self.version += 1
        elif m >= INSP_SET and m < INSP_SET + 7:  # (the inspector's controls: the same choices as the sentence's words)
            if self.asking >= 0 and self.has_chart(self.asking):
                var c = self.chart_of(self.asking)
                var sj = self.tile_sheet_index(self.tiles[self.asking - TILE_REF].source) if self.asking >= TILE_REF else -1
                if sj >= 0:
                    ref sf = self.tables.cards[sj].sheet
                    var was = chart_sentence(c, sf)
                    if apply_choice(c, sf, m - INSP_SET, event.number) and chart_sentence(c, sf) != was:
                        self.set_chart(self.asking, c^)
                else:
                    var was = chart_sentence(c, self.frame)
                    if apply_choice(c, self.frame, m - INSP_SET, event.number) and chart_sentence(c, self.frame) != was:
                        self.set_chart(self.asking, c^)
            self.version += 1
        elif m == NUM_PICK or m == NUM_LO or m == NUM_HI:  # the Rows page's number condition
            if self.asking >= 0 and self.has_chart(self.asking):
                var c = self.chart_of(self.asking)
                var ncol = c.num_col if c.num_col >= 0 else c.value
                var was = chart_sentence(c, self.frame)
                if m == NUM_PICK:
                    if 0 <= event.number <= NUM_AT_MOST:
                        if c.num_col != ncol:  # (bounds are in their column's units: a new column starts from zero)
                            c.num_lo = 0
                            c.num_hi = 0
                        c.num_op = event.number
                        c.num_col = ncol if event.number != NUM_ANY else -1
                else:
                    var shown = self.frame.format_value(ncol, Int64(c.num_lo if m == NUM_LO else c.num_hi), total=True)
                    var typed = typed_amount(event.text, self.frame, ncol)  # (as the Ask field reads it)
                    if String(event.text.strip()) == shown:  # (Return on the field's own words changes nothing)
                        pass
                    elif typed:
                        if m == NUM_LO:
                            c.num_lo = typed.value()
                        else:
                            c.num_hi = typed.value()
                        if c.num_op == NUM_BETWEEN and c.num_lo > c.num_hi:  # (typed the wrong way round: between still means between)
                            var lo = c.num_hi
                            c.num_hi = c.num_lo
                            c.num_lo = lo
                        c.num_col = ncol
                    else:
                        var write = metres_or_millions(words_of(event.text))
                        self.message = "Not understood: “" + event.text + "”. Write " + (write if write != "" else String("a number like 1,000.50"))
                if chart_sentence(c, self.frame) != was:
                    self.set_chart(self.asking, c^)
            self.version += 1
        elif m == ASK_CHANGE:  # (typing changes nothing else on screen: no rebuild under the field, so Return is never lost)
            self.ask_text = event.text
        elif m == ASK_SUBMIT:
            if self.asking >= 0 and self.has_chart(self.asking) and event.text != "":
                var c = self.chart_of(self.asking)
                var said = ask(c, self.frame, event.text)
                if len(said.changed) > 0:  # (an ask that leaves the chart as it was logs no Undo step and moves nothing)
                    self.set_chart(self.asking, c^)
                    self.lit = said.changed.copy()
                self.message = ask_reply(said)  # (what it took: in the status bar, once; the sentence marks the words)
                self.ask_said = self.message if len(said.skipped) > 0 or len(said.understood) == 0 else String("")  # (under the field only what it couldn't use)
                self.ask_text = ""
            self.version += 1
        elif m == FILTER_COL:
            var texts = self.texts()
            if 0 <= event.number <= len(texts):
                self.filter = ReportFilter(texts[event.number - 1] if event.number > 0 else -1, 0)
                self.refresh()
        elif m == FILTER_VALUE:
            if self.filter.col >= 0 and 0 <= event.number < groups_of(self.frame, self.filter.col):
                self.filter.code = event.number
                self.refresh()
        elif m == STYLE_BOLD or m == STYLE_ITALIC or m == STYLE_UNDERLINE or m == STYLE_STRIKE:
            var part = BOLD if m == STYLE_BOLD else (ITALIC if m == STYLE_ITALIC else (UNDERLINE if m == STYLE_UNDERLINE else STRIKE))
            var at = self.style_target()
            if at[0] >= 0:
                var on = self.frame.style_of(at[0], at[1]).bits & part != 0
                self.restyle(part, 0 if on else part)
        elif m >= STYLE_ALIGN and m <= STYLE_ALIGN + ALIGN_RIGHT:
            self.restyle(ALIGN_MASK, align_bits(m - STYLE_ALIGN))
        elif m >= SET_INK and m <= SET_INK + 8:
            self.picking = 0
            self.restyle(INK_MASK, ink_bits(m - SET_INK))
        elif m >= SET_FILL and m <= SET_FILL + 8:
            self.picking = 0
            self.restyle(FILL_MASK, fill_bits(m - SET_FILL))
        elif m == PICK_INK or m == PICK_FILL:
            self.picking = 0 if self.picking == m else m
            self.version += 1
        elif m == PICK_CLOSE:
            self.picking = 0
            self.version += 1
        elif m == SWATCH:
            var k = swatch_at(event.x, event.y)
            if event.number == TAP and k >= 0 and self.picking != 0:
                var fill = self.picking == PICK_FILL
                self.picking = 0
                self.restyle(FILL_MASK if fill else INK_MASK, fill_bits(k) if fill else ink_bits(k))
        elif m == CLEAR_FORMAT:
            var at = self.style_target()
            if at[0] >= 0:
                self.frame.clear_style(at[0], at[1])
                self.after_style(at[0], at[1])
        elif m == TAB or m == TAB + 1:
            if self.sheet_tab == m - TAB and self.renaming < 0:  # the current tab again: rename it
                self.renaming = m - TAB
            else:
                self.sheet_tab = m - TAB
                self.follow_tab()
                self.renaming = -1
                self.picking = 0
            self.version += 1
        elif m == RENAME_TAB:
            self.renaming = self.sheet_tab
            self.version += 1
        elif m == RENAME_SUBMIT:
            var name = String(event.text.strip())
            if name == "":
                self.message = "A tab needs a name: type one, or press Escape to keep " + (self.sheet_name if self.renaming == 0 else self.report_name)
            elif name.byte_length() > 64:
                self.message = "That name is too long: 64 letters at most"
            else:
                var was = self.sheet_name if self.renaming == 0 else self.report_name
                if self.renaming == 0:
                    self.sheet_name = name
                elif self.renaming == 1:
                    self.report_name = name
                self.message = "Renamed " + was + " to " + name
                self.renaming = -1
            self.version += 1
        elif m == RENAME_CANCEL:
            self.renaming = -1
            self.message = "Kept the name"
            self.version += 1
        elif m == UNDO and len(self.chart_undo) > 0 and self.chart_undo[len(self.chart_undo) - 1][0] >= self.frame.undo_depth():
            var last = self.chart_undo.pop()  # (a chart change came after the table's last change: it goes first)
            if self.has_chart(last[1]):
                self.set_chart(last[1], last[2].copy(), logged=False)
                self.message = "Undid a chart change: " + chart_sentence(self.chart_of(last[1]), self.frame)
            self.lit = List[Int]()
            self.version += 1
        elif m == UNDO and self.uses(self.frame.undo_drops()) != "":
            var gone = self.frame.undo_drops()
            self.message = "Can't undo the formula column " + self.frame.name(gone) + " yet: " + self.uses(gone) + " reads it. Remove that first"
            self.version += 1
        elif m == UNDO and self.frame.waits_for(self.frame.undo_drops()) != "":
            var gone = self.frame.undo_drops()
            self.message = "Can't undo the formula column " + self.frame.name(gone) + ": " + self.frame.waits_for(gone) + " reads it, and the workbook keeps both"
            self.version += 1
        elif m == UNDO:
            var gone = self.frame.undo_drops()
            if gone >= 0:  # (what only looks at the column lets go of it: a sort, the Report's tile column)
                if self.grid.sort_col == gone:
                    self.grid.clear_order()
                if self.report_col == gone:
                    self.report_col = self.first_number()
            if self.frame.undo():
                self.grid.min_widths = List[Float64]()  # (a formula column may have gone)
                self.grid.prepare(self.frame, self.font, self.pal)
                if self.grid.cur_col >= self.frame.columns():
                    self.grid.select(self.grid.cur_row, self.frame.columns() - 1)
                if self.grid.cur_row >= self.frame.rows():  # (an added row taken back: the selection stays in the table, or reading it asserts)
                    self.grid.select(self.frame.rows() - 1, max(self.grid.cur_col, 0))
                self.grid.redraw()
                self.select_cell(self.grid.cur_row, self.grid.cur_col)
                self.refresh()
                self.message = "Undid " + self.frame.last_undone + " (" + self.sheet_name + ")"
            else:
                self.message = "Nothing to undo"
            self.version += 1

    def change_columns(mut self, k: Int, m: Int, choice: Int):
        """The inspector's Value, Rows or Columns of pivot k: the choices are the columns of the table it reads."""
        var want = self.wanted_pivot(k)
        var j = self.tables.named(want.source) if want.source != "" else -1
        if want.source != "" and j < 0:
            return
        var nums = number_columns(self.tables.cards[j].sheet) if j >= 0 else self.numbers()
        var texts = text_columns(self.tables.cards[j].sheet) if j >= 0 else self.texts()
        if m == OBJ_VALUE and 0 <= choice < len(nums):
            want.value = nums[choice]
        elif m == OBJ_GROUP and 0 <= choice < len(texts):
            want.group = texts[choice]
        elif m == OBJ_ACROSS and 0 <= choice <= len(texts):
            want.across = texts[choice - 1] if choice > 0 else -1
        want.selected = -1
        var said = object_title(want, self.tables.cards[j].sheet) if j >= 0 else object_title(want, self.frame)
        self.change_pivot(k, want^, said)

    def change_source(mut self, k: Int, choice: Int):
        """The inspector's Table: the pivot reads that table now (0 the sheet's own, else a card), with its defaults."""
        if not (0 <= choice <= len(self.tables)):
            return
        var name = self.tables.cards[choice - 1].name if choice > 0 else String("")
        var want = self.wanted_pivot(k)
        if name == want.source:
            return
        var texts = groupings_of(self.tables.cards[choice - 1].sheet) if choice > 0 else groupings_of(self.frame)
        var nums = number_columns(self.tables.cards[choice - 1].sheet) if choice > 0 else number_columns(self.frame)
        if len(texts) == 0 or len(nums) == 0:
            self.message = "A pivot needs a number column and a text column to group by: " + (name if name != "" else self.sheet_name) + " has no such pair"
            self.version += 1
            return
        var by = down_and_across(self.tables.cards[choice - 1].sheet, texts) if choice > 0 else (texts[0], texts[1] if len(texts) > 1 else -1)
        want.source = name
        want.value = nums[0]
        want.group = by[0]
        want.across = by[1]
        want.selected = -1
        self.change_pivot(k, want^, "The pivot reads " + (name if name != "" else self.sheet_name) + " now")

    # ---------- drawing ----------

    def jobs_message(self) -> Int:
        return JOBS_WAKE

    def describe(self, canvas: Int, first: Int, count: Int) -> String:
        """A chart's numbers, or the grid's shown rows, as tab-separated text for an agent (D-163). The grid: the header, then `count` rows from
        shown row `first` (count 0: what fits on screen, or 25 before the grid has been drawn)."""
        if self.screen != SHEET:
            return ""
        if self.editor and self.editor.value().draws(canvas):
            return self.editor.value().describe()
        if self.media.draws(canvas):
            return self.media.describe(canvas)  # (a video: its time and how to seek; a picture: what it is)
        if self.tracks.draws(canvas):
            for k in range(len(self.tracks)):
                if self.tracks.canvas(k) <= canvas < self.tracks.canvas(k) + 2:
                    return self.tracks.describe(canvas, self.track_time(k))
        if self.tables.draws(canvas):
            return self.tables.describe(canvas, first, count)  # (a table card: its rows)
        if DOCS_CANVAS <= canvas < DOCS_CANVAS + len(self.docs):
            return self.docs[canvas - DOCS_CANVAS].describe()  # (a folder: the document shown, what's marked)
        if 10 <= canvas < 10 + len(self.objects) and self.objects[canvas - 10].kind == OBJ_CHART:
            return chart_text(self.objects[canvas - 10], self.frame)  # (a chart: its bars' numbers)
        if canvas != 0:
            return ""
        var cols = self.frame.grid_columns()
        var out = String()
        for c in range(cols):
            out += ("\t" if c > 0 else "") + self.frame.grid_name(c)
        var n = count if count > 0 else (self.grid.rows_in(self.grid.size[1]) if self.grid.size[1] > 0 else 25)
        var i = self.grid.top + first
        var got = 0
        while got < n:
            var r = self.grid.shown_row(i, self.frame)
            if r < 0:
                break
            i += 1
            if not self.frame.grid_alive(r):
                continue
            out += "\n"
            for c in range(cols):
                out += ("\t" if c > 0 else "") + self.frame.grid_text(c, r)
            got += 1
        return out

    def spot(self, canvas: Int, name: String) -> Tuple[Float64, Float64]:
        """Where a grid's column header is drawn (App.spot): a table card's, or the sheet's own table's."""
        if self.tables.draws(canvas):
            return self.tables.spot(canvas, name)
        if canvas == 0 and self.has_table:
            return self.grid.header_spot(name, self.frame)
        return (-1.0, -1.0)

    def draw_scene(mut self, canvas: Int, mut scene: Scene) -> Bool:
        """The grid as a display list (goal 26; hosts that can draw one: GTK with MOJOUI_SCENE=1)."""
        if canvas != 0:
            return False
        self.pal = skin_palette(self.skin, self.accent(), self.dark())
        self.grid.draw_scene(scene, self.frame, self.font, self.pal)
        return True

    def chart_palette(self) -> Palette:
        """Charts draw in the skin's first series colour (Liquid's: the brand's green, D-4733)."""
        var base = skin_palette(self.skin, self.accent(), self.dark())
        return self.pal.with_accent(base.data(0))

    def draw(mut self, canvas: Int, mut surface: Surface):
        self.pal = skin_palette(self.skin, self.accent(), self.dark())  # (the mode's tint, as the chrome has it)
        if 0 <= canvas < len(self.chart_sizes):
            self.chart_sizes[canvas] = (surface.points_width(), surface.points_height())
        if self.editor and self.editor.value().draws(canvas):
            self.editor.value().draw(canvas, surface, self.pal, self.font)
            return
        if self.tracks.draws(canvas):
            for k in range(len(self.tracks)):
                if self.tracks.canvas(k) <= canvas < self.tracks.canvas(k) + 2:
                    self.tracks.draw(canvas, surface, self.font, self.pal, self.track_time(k))
            return
        if canvas == PEEK_CANVAS:
            self.peek.draw(surface, self.pal)
            return
        if canvas == SIDECAR_HANDLE_CANVAS:
            draw_sidecar_handle(surface, self.pal, self.sidecar.dock == DOCK_BOTTOM, self.sidecar.handle_hot)
            return
        if canvas == QB_SIDE_CANVAS:
            draw_sidecar_handle(surface, self.pal, False, self.qb.side_hot)
            return
        if canvas == QB_SPLIT_CANVAS:
            draw_sidecar_handle(surface, self.pal, True, self.qb.split_hot)
            return
        if canvas == 0:
            self.grid.draw(surface, self.frame, self.font, self.pal)
        elif canvas == 1:
            self.preview.draw(surface, self.frame, self.font, self.pal)
        elif canvas == ISLAND_CANVAS:
            self.island.still = self.island.still or surface.still
            self.island.draw(surface, self.font, self.pal, now_ns())
        elif canvas == SWATCH_CANVAS:
            var col = self.grid.cur_col
            var st = self.frame.style_of(col, self.grid.cur_row) if col >= 0 else CellStyle()
            draw_swatches(surface, st.fill() if self.picking == PICK_FILL else st.ink(), self.picking == PICK_FILL, self.font, self.pal)
        elif 10 <= canvas < 10 + len(self.objects):
            var shown = self.held_of(canvas - 10)
            var cv = chart_view(shown.value().copy() if shown else self.objects[canvas - 10].copy(), self.frame)
            cv.draw(surface, self.font, self.chart_palette())
            if shown:  # (its numbers are coming: the old picture, faded, until they land)
                draw_rect(surface, 0, 0, Float64(surface.width), Float64(surface.height), with_alpha(self.pal.card, 0.55))
            if self.objects[canvas - 10].moved < MOVE_FRAMES:  # (mid-move: the next frame draws it further along)
                self.objects[canvas - 10].moved += 1
                surface.again = True
        elif self.media.draws(canvas):
            self.media.draw(canvas, surface, self.pal)
        elif DOCS_CANVAS <= canvas < DOCS_CANVAS + len(self.docs):
            self.docs[canvas - DOCS_CANVAS].card.draw(surface, self.pal)
            if self.docs[canvas - DOCS_CANVAS].card.wants()[0] >= 0:  # (the size it's drawn at asks for a sharper page: a job)
                self.doc_feeds[canvas - DOCS_CANVAS].poll(self.docs[canvas - DOCS_CANVAS])
        elif self.tables.draws(canvas):
            self.tables.draw(canvas, surface, self.font, self.pal)
        elif 60 <= canvas < 60 + len(self.tiles):
            var sj = self.tile_sheet_index(self.tiles[canvas - 60].source)
            if sj == -2:
                surface.fill(self.pal.card)
            else:
                var cv = chart_view(self.tiles[canvas - 60].chart, self.tables.cards[sj].sheet) if sj >= 0 else chart_view(self.tiles[canvas - 60].chart, self.frame)
                cv.draw(surface, self.font, self.chart_palette())
                if self.tiles[canvas - 60].chart.moved < MOVE_FRAMES:
                    self.tiles[canvas - 60].chart.moved += 1
                    surface.again = True
        else:
            surface.fill(self.pal.card)  # (a KPI tile's sparkline: none yet)

    # ---------- screens ----------

    def view(self) -> View:
        if self.screen == IMPORT:
            return self.import_screen()
        if self.screen == SHEET and self.editor:
            return self.editor.value().view(self.pal).padding(16, 20)
        if self.screen == SHEET:
            return self.sheet_screen()
        if self.screen == ROBOT_SCREEN:
            return self.robot_screen()
        return self.start_screen()

    def gpu_chip(self) -> String:
        if self.frame.device:
            return "● " + self.frame.device_name + " · ready"
        return "● CPU"

    def start_screen(self) -> View:
        """The Start screen (docs/design/universal/kit.html, 7): a side column of actions, a drop zone, recent files, samples."""
        var side = List[View]()
        side.append(Button("Start", NO_MSG, SUBTLE, icon="file").fill().align(START))  # (rows read from their leading edge, one icon set)
        side.append(Button("New blank sheet", BLANK, SUBTLE, icon="grid").fill().align(START))
        side.append(FilePicker("Open file…", PICK, style=SUBTLE, icon="open", accept=self.open_types()).fill().align(START))
        if not self.away():  # (mojoui.robotsearch refuses a visitor's pool; open_fleet refuses on the public copy and a team's server)
            side.append(FilePicker("Robot search…", ROBOT_PICK, style=SUBTLE, icon="search", accept=".parquet").fill().align(START).tag("robot-search")
                        .tooltip("A pool of robot episodes (an omxcore moments index): tap a clip, get every episode like it"))
            side.append(FilePicker("Open robot bags…", FLEET_PICK, style=SUBTLE, icon="route", accept="folder").fill().align(START).tag("open-bags")
                        .tooltip("A folder of ROS 2 bags (one row per run, every topic joined on time, the cameras as videos), or a LeRobot dataset (one row per episode)"))
        side.append(FilePicker("Table", PICK_TABLE, style=SUBTLE, icon="table", accept=".csv,.tsv,.txt,.parquet").fill().align(START).tooltip("A CSV or Parquet file as a table card on a new sheet (read in the background)").tag("insert-table"))
        if not self.public:  # (the public copy shows only what a visitor can use there, goal 62)
            side.append(HStack(Icon("database", 16), Text("Connect a database", CAPTION), Spacer(), Text("soon", CAPTION).tone(TONE_ACCENT), spacing=10).fill().align(CENTER).padding(6, 12).tag("soon").tooltip("With MX frame, next"))
        side.append(Divider().fill())
        side.append(Button("Settings…", SETTINGS, SUBTLE, icon="settings").fill().align(START))
        side.append(Spacer())
        side.append(Card(Text(self.gpu_chip(), CAPTION).tone(TONE_GOOD), Text("Parquet files bigger than memory open too: streamed from disk, and you can still edit and save them.", CAPTION), spacing=4, tone=CARD_GOOD).fill())
        var sidebar = Card(VStack(side^, spacing=6).fill().grow().align(START), spacing=0).width(300).fill()
        var drop = Card(
            HStack(Icon("upload", 28),
                   VStack(Text("Drop a CSV, Parquet or .omx file here", HEADLINE),
                          Text("or choose a file. A million rows is fine: you see a preview first, and the rest loads while you work.", CAPTION), spacing=4).align(START),
                   Spacer(), FilePicker("Choose a file", PICK, style=SUBTLE if self.starter.has() else PROMINENT, icon="import", accept=self.open_types()), spacing=16).fill().align(CENTER),
            spacing=0,
        ).fill()
        var recent = List[View]()
        if len(self.recent) == 0:
            recent.append(HStack(Text("Files you open show up here.", CAPTION), Spacer()).fill())
        for k in range(min(len(self.recent), 6)):
            recent.append(HStack(Icon("file", 16), Text(file_name(self.recent[k])), Text("" if self.public else self.recent[k], CAPTION), Spacer(),  # (the public copy: names, never server paths)
                                 Button("Open", RECENT + k, SUBTLE), spacing=12).fill().align(CENTER))
        var cards = List[View]()
        cards.append(Card(Text("Orders", HEADLINE), Text("1M rows · a year of sales by region, product and carrier", CAPTION), Spacer(),
                          Button("Open the sample", SAMPLE, icon="sample"), spacing=8).width(330).height(150))
        cards.append(Card(Text("Blank sheet", HEADLINE), Text("An empty table to type into", CAPTION), Spacer(),
                          Button("New blank sheet", BLANK, icon="grid"), spacing=8).width(330).height(150))
        if not self.public:
            cards.append(Card(Text("Taxi trips", HEADLINE), Text("100M rows · a GPU workout (docs/scale.md)", CAPTION), Spacer(), Text("Coming with MX frame", CAPTION), spacing=8).width(330).height(150))
        var samples = HStack(cards^, spacing=16)
        var top = List[View]()
        if self.fleet_job and self.fleet_far != "":
            top.append(Card(HStack(Icon("download", 28),
                                   VStack(Text("Fetching " + self.fleet_path, HEADLINE),
                                          Text("Only what its table needs, no video · " + self.fleet_far, CAPTION).tag("fetch-said"),
                                          ProgressBar(self.fleet_share).fill().label("Fetching the dataset"), spacing=6).grow().align(START),
                                   Button("Stop", FLEET_STOP, SUBTLE).tag("fetch-stop"), spacing=16).fill().align(CENTER), spacing=0).fill().tag("fetching"))
        if self.starter.has():  # (a starter: its story first, mojoui.starterpanel)
            top.append(Text("Try the story", HEADLINE))
            top.append(self.story.start_card(self.starter))
        top.append(Text("Open a file", HEADLINE))
        top.append(drop^)
        if not self.away():  # (a link or a folder is this machine's to open: open_typed refuses elsewhere)
            top.append(Text("Open a dataset link or folder", HEADLINE))
            top.append(Card(HStack(Icon("external-link", 28),
                                   TextField(self.link_text, "hf://owner/name, a huggingface.co/datasets/… address, or a folder on this machine", on_change=LINK_TEXT, on_submit=LINK_OPEN)
                                   .grow().tag("open-link").label("Open a dataset link or folder"),
                                   Button("Open", LINK_OPEN, SUBTLE).tag("open-link-go"), spacing=16).fill().align(CENTER), spacing=0).fill())
        if self.message != "":  # (why it didn't open, beside what was asked)
            top.append(Text(self.message, CAPTION).tone(TONE_WARN).tag("start-said"))
        top.append(Text("Recent", HEADLINE))
        top.append(Card(VStack(recent^, spacing=8).fill(), spacing=8).fill())
        top.append(Text("Try a sample", HEADLINE))
        top.append(samples^)
        var main = VStack(top^, spacing=16).grow().align(START)
        var body = HStack(sidebar, main, spacing=24).padding(24, 32).fill().grow().align(STRETCH)
        var parts = List[View]()
        parts.append(self.menu_bar())
        if self.win_w < 700:  # (a phone gets a look, not a layout of its own yet: goal 62's assumption; the window's whole width,
            # above the columns: in the main column a phone's ~90 points wrapped it a letter a line, round 3)
            parts.append(VStack(Text("", CAPTION).height(86), Card(Text("omxplorer is best on a laptop or a desktop: the story's cards need the room.", CAPTION).tone(TONE_ACCENT).max_width(300),
                                     spacing=0).fill().tag("best-on-laptop"), spacing=0).padding(0, 16).fill())  # (300: the page is laid out 480 wide, a phone shows 390; the empty line keeps it below the menu bar's floating island)
        parts.append(body^)
        parts.append(StatusBar(["Ready"], "omxplorer · omxcode"))
        for o in self.overlays():
            parts.append(o.copy())
        return VStack(parts^, spacing=0).fill().grow()

    def robot_w(self) -> Int:
        """Robot search's page width: the window less its margins (16 a side on a phone, 32 on a wider window)."""
        return self.view_w - (32 if self.view_w < 700 else 64)

    def open_robots(mut self, path: String):
        """Robot search over the pool at `path` (an omxcore moments index, e.g. omxcore's build/robotics/index.parquet)."""
        if not self.path_allowed(path):
            self.message = "That pool isn't part of this shared investigation"
            self.version += 1
            return
        self.robot.open(path)  # (it says so when it won't: a visitor's pool)
        self.screen = ROBOT_SCREEN
        self.version += 1

    def robot_screen(self) -> View:
        """Robot search by example (mojoui.robotsearch, goal 71): the page, the menu bar over it, Start to go back."""
        var phone = self.view_w < 700
        var parts = List[View]()
        if not phone:  # (a phone gets the page alone: the menu bar and its island are wider than a phone, 581 points)
            parts.append(self.menu_bar())
        var back = HStack(Button("Start", BACK, SUBTLE, icon="back").tag("robot-start"), Spacer(), spacing=8).fill()
        var page = VStack(back^, self.robot.view(self.robot_w()), spacing=8).fill().align(STRETCH)
        parts.append(Scroll(page^.padding(16 if phone else 24, 16 if phone else 32), height=0).fill().grow().tag("robot-page"))
        if not phone:  # (the page says the pool's line itself)
            parts.append(StatusBar([self.robot.pool_line()], "omxplorer · omxcode"))
        for o in self.overlays():
            parts.append(o.copy())
        for o in self.robot.overlays():
            parts.append(o.copy())
        return VStack(parts^, spacing=0).fill().grow()

    def import_screen(self) -> View:
        """Import, step 2 (docs/design/liquid.md): a centred sheet: the file's facts and the steps, a preview of the first
        rows, then one left-aligned row per column (name, type, empty, distinct, first values), then Back and Create table."""
        var rows = List[View]()
        rows.append(self.import_row(Text("COLUMN", CAPTION), Text("TYPE", CAPTION), Text("EMPTY", CAPTION), Text("DISTINCT", CAPTION), Text("FIRST VALUES", CAPTION)))
        for k in range(len(self.imp.columns)):
            ref c = self.imp.columns[k]
            var first = String("")
            for s in range(min(3, len(c.sample))):
                first += ("  ·  " if s > 0 else "") + c.sample[s]
            rows.append(self.import_row(Text(c.name).tone(TONE_STRONG), Text(kind_name(c.kind)).tone(TONE_ACCENT),
                                        Text(grouped(c.empty) if c.empty >= 0 else "—").tone(TONE_WARN if c.empty > 0 else 0),
                                        Text(grouped(c.distinct) if c.kind == TEXT else "—"), Text(first, CAPTION)))
        var note = String("Empty cells stay empty; a column's type can change later from its menu.")
        if len(self.imp.skipped) > 0:
            note = String(len(self.imp.skipped)) + " more columns aren't read (4,096 is the limit)"
        if self.imp.streamed():
            note = "Too big for memory: streamed from disk, a row group at a time. You can edit, chart and save it as usual; its empty cells aren't counted up front."
        var dialog = Card(
            HStack(VStack(Text("Import " + file_name(self.imp.path), HEADLINE),
                          Text(grouped(self.imp.rows) + " rows · " + String(len(self.imp.columns)) + " columns · "
                               + ("streamed, opened in " if self.imp.streamed() else "read in ") + fixed(self.imp.seconds, 2) + " s", CAPTION).tone(TONE_GOOD), spacing=2).align(START),
                   Spacer(), Text("✓ File   ›   2  Columns   ›   3  Table", CAPTION), spacing=12).fill().align(CENTER),
            Card(Canvas(1, self.version + self.preview.version, on_gesture=PREVIEW).fill().height(300).tag("import-preview"), spacing=0).padding(0).fill(),  # (framed: the preview ends where Columns begins)
            Text("Columns", HEADLINE),
            Scroll(VStack(rows^, spacing=0).fill(), height=250).fill().tag("import-columns"),
            Spacer(),
            HStack(Button("Back", BACK), Text(note, CAPTION).tone(TONE_WARN if self.imp.streamed() or len(self.imp.skipped) > 0 else 0), Spacer(),
                   Button("Create table", CREATE, style=PROMINENT, icon="table"), spacing=14).fill().align(CENTER),
            spacing=14,
        ).max_width(1120).fill().grow().tag("import")  # (at most 1120: a fixed width that also fills made AppKit shrink the window to fit it)
        return VStack(dialog, spacing=0).padding(28, 40).fill().grow().align(CENTER)

    def import_row(self, name: View, kind: View, empty: View, distinct: View, first: View) -> View:
        """One row of the import's column table: fixed columns, left-aligned, a hairline under it."""
        return VStack(HStack(name.copy().width(180), kind.copy().width(140), empty.copy().width(110), distinct.copy().width(110), first.copy(), Spacer(), spacing=12)
                      .fill().align(CENTER).height(34), Divider().fill(), spacing=0).fill()

    def menu_bar(self) -> View:
        """The app bar the screens other than the sheet carry: the mark, every menu, the island (the sheet wears the ribbon)."""
        return AppBar("omxplorer", self.menus(False), self.island_views())

    def menus(self, ribbon: Bool) -> View:
        """The menus every screen carries (on a Mac, the system menu bar), with their shortcuts. Under the ribbon (`ribbon`) only
        File shows; the others are .hidden(): their items still lend their shortcuts (Ctrl+Shift+I, Ctrl+B…) and stay an
        agent's menu tools, and a Mac's system menu bar still shows them all (goal 76, D-7604)."""
        var on_sheet = self.screen == SHEET
        var edits = on_sheet  # (a streamed file edits too, D-213)
        var col = self.ctx_col if self.ctx_col >= 0 else self.grid.cur_col
        var style = self.frame.format_of(col).style if on_sheet and col >= 0 else AUTO
        var format_as = Submenu("Format as", [Item("Number", FMT_NUMBER, checked=style == NUMBER, disabled=not on_sheet),
                                               Item("Currency", FMT_CURRENCY, checked=style == CURRENCY, disabled=not on_sheet),
                                               Item("Percent", FMT_PERCENT, checked=style == PERCENT, disabled=not on_sheet)], icon="format")
        var cells = on_sheet and self.sheet_tab == 0  # (formats apply to the sheet's cells; the Report has none)
        var st = self.frame.style_of(self.grid.cur_col, self.grid.cur_row) if cells and self.grid.cur_col >= 0 else CellStyle()
        var inks = List[View]()
        var fills = List[View]()
        for k in range(9):
            inks.append(Item(swatch_name(k), SET_INK + k, checked=st.ink() == k, disabled=not cells))
            fills.append(Item("None" if k == 0 else swatch_name(k), SET_FILL + k, checked=st.fill() == k, disabled=not cells))
        var menus: List[View] = [
            Menu("File", [Item("New blank sheet", BLANK, icon="grid", shortcut="Ctrl+N"), Item("Open…", BACK, icon="open", shortcut="Ctrl+O", disabled=not on_sheet),
                          Separator(), Item("Save", SAVE, icon="save", shortcut="Ctrl+S", disabled=not edits),
                          Item("Export CSV", EXPORT_CSV, icon="download", disabled=not on_sheet),
                          Item("Publish to server…", PUBLISH_OPEN, icon="upload", disabled=not edits or not self.can_publish()).tag("person-only-publish"), Separator(),
                          Item("Settings…", SETTINGS, icon="gear", shortcut="Ctrl+,")]),
            Menu("Edit", [Item("Undo", UNDO, icon="undo", shortcut="Ctrl+Z", disabled=not on_sheet), Separator(),
                          Item("Copy", COPY, icon="copy", shortcut="Ctrl+C", disabled=not on_sheet or self.sheet_tab != 0), Separator(),  # (a streamed file's formats can be undone)
                          Item("Add row", ADD_ROW, icon="row-plus", shortcut="Ctrl+Shift+R", disabled=not edits)]),
            Menu("View", [Item("Inspector", TOGGLE_INSPECTOR, checked=self.inspector_open, shortcut="Ctrl+Shift+I", disabled=not on_sheet),
                          Item("Pin ribbon", RIBBON_PIN, checked=self.ribbon_pinned, shortcut="Ctrl+F1", disabled=not on_sheet),
                          Item("Sidecar", SIDECAR_TOGGLE, checked=self.sidecar.is_open(), shortcut="Ctrl+Shift+S", disabled=not on_sheet),
                          Item("Dock sidecar right / bottom", SIDECAR_FLIP, shortcut="Ctrl+Shift+D", disabled=not on_sheet or not self.sidecar.is_open()), Separator(),
                          Item("Data", RIBBON_TAB + DEST_DATA, icon="sheet", checked=on_sheet and self.dest == DEST_DATA, shortcut="Ctrl+1", disabled=not on_sheet),
                          Item("Queries", RIBBON_TAB + DEST_QUERIES, icon="database", checked=on_sheet and self.dest == DEST_QUERIES, shortcut="Ctrl+2", disabled=not on_sheet),
                          Item("Report", RIBBON_TAB + DEST_REPORT, icon="chart-bar", checked=on_sheet and self.dest == DEST_REPORT, shortcut="Ctrl+3", disabled=not on_sheet), Separator(),
                          Item("Mark row ★", MARK_ROW, icon="sparkles", shortcut="Ctrl+M", disabled=not on_sheet),
                          Item("Next marked ★", NEXT_MARKED, icon="arrow-right", shortcut="Ctrl+Shift+M", disabled=not on_sheet),
                          Item("Previous marked ★", PREV_MARKED, icon="arrow-left", shortcut="Ctrl+Alt+M", disabled=not on_sheet),
                          Item("Run query", QB_MSG + QB_RUN, icon="play", shortcut="Ctrl+Enter", disabled=not on_sheet or self.dest != DEST_QUERIES), Separator(),
                          Item("Rename tab…", RENAME_TAB, icon="rename", disabled=not on_sheet), Separator(),
                          Item("Close panel", DOCK_CLOSE, icon="x", shortcut="Escape", disabled=not on_sheet or not self.inspector_open or self.grid.editing)]),
            Menu("Insert", [Item("Chart", INSERT_CHART, icon="chart-bar", shortcut="Ctrl+Shift+C", disabled=not on_sheet),
                            Item("Pivot table", INSERT_PIVOT, icon="pivot", shortcut="Ctrl+Shift+P", disabled=not on_sheet),
                            Item("Video…", INSERT_VIDEO, icon="video", disabled=not on_sheet), Item("Image…", INSERT_IMAGE, icon="image", disabled=not on_sheet),
                            Item("Table…", INSERT_TABLE, icon="table", disabled=not on_sheet), Item("SQL query…", QUERY_OPEN, icon="database", disabled=not on_sheet),
                            Item("Compare inspections…", COMPARE_OPEN, icon="chart", disabled=not on_sheet or len(self.place_tables()) < 2), Separator(),
                            Item("Formula column", NEW_FORMULA, icon="formula", checked=self.formula_open, disabled=not edits),
                            Item("Row", ADD_ROW, icon="row-plus", disabled=not edits)]),
            Menu("Row", self.hand_items()),
            Menu("Data", [Item("Sort smallest first", SORT_ASC, icon="sort", shortcut="Ctrl+Shift+↑", disabled=not edits),
                          Item("Sort largest first", SORT_DESC, shortcut="Ctrl+Shift+↓", disabled=not edits), Separator(), format_as.copy()]),
            Menu("Format", [Item("Bold", STYLE_BOLD, icon="bold", shortcut="Ctrl+B", checked=st.bold(), disabled=not cells),
                            Item("Italic", STYLE_ITALIC, icon="italic", shortcut="Ctrl+I", checked=st.italic(), disabled=not cells),
                            Item("Underline", STYLE_UNDERLINE, icon="underline", shortcut="Ctrl+U", checked=st.underline(), disabled=not cells),
                            Item("Strikethrough", STYLE_STRIKE, icon="strikethrough", shortcut="Ctrl+5", checked=st.strike(), disabled=not cells), Separator(),
                            Submenu("Text colour", inks^, icon="text-colour"), Submenu("Fill colour", fills^, icon="fill"),
                            Submenu("Align", [Item("Automatic", STYLE_ALIGN + AUTO_ALIGN, checked=st.align() == AUTO_ALIGN, disabled=not cells),
                                              Item("Left", STYLE_ALIGN + ALIGN_LEFT, checked=st.align() == ALIGN_LEFT, disabled=not cells),
                                              Item("Centre", STYLE_ALIGN + ALIGN_CENTRE, checked=st.align() == ALIGN_CENTRE, disabled=not cells),
                                              Item("Right", STYLE_ALIGN + ALIGN_RIGHT, checked=st.align() == ALIGN_RIGHT, disabled=not cells)], icon="align-left"),
                            Separator(), format_as.copy(), Item("Clear formatting", CLEAR_FORMAT, icon="clear-format", disabled=not cells), Separator(),
                            Item("Format inspector", TOGGLE_INSPECTOR, icon="format", checked=self.inspector_open, disabled=not on_sheet)]),
            Menu("Help", [Item("About omxplorer", ABOUT, icon="file")]),
            arrange_menu(ARRANGE, disabled=not on_sheet or self.sheet_tab != 0).hidden(),  # (the canvas's keys: Super or Alt, goal 78; never a row of its own)
        ]
        if ribbon:
            for k in range(1, len(menus)):
                menus[k] = menus[k].copy().hidden()
        return MenuBar(menus^)

    def island_views(self) -> List[View]:
        """The status island at the bar's far end: the document, the GPU and what's happening, in one place (D-255)."""
        var t = now_ns()
        var moving = self.island.wants_frames(t) or self.charts.busy() or Bool(self.col_job) or Bool(self.opening) or Bool(self.opening_doc) or len(self.col_orphans) > 0 or Bool(self.video.analyzing) or Bool(self.video.reeling) or self.work.busy() or Bool(self.comparing) or Bool(self.packing) or Bool(self.doc_opening) or self.docs_busy() or Bool(self.log_index_job) or self.addm.busy() or Bool(self.fleet_job) or Bool(self.rows_job) or Bool(self.watching) or self.pub.busy() or (self.screen == ROBOT_SCREEN and (self.robot.busy() or self.robot.playing()))
        var says = self.island.now.lead + (" · " + self.island.now.text if self.island.now.text != "" else String(""))
        var island: List[View] = [IslandView(ISLAND_CANVAS, self.island_v, ISLAND_TAP, ISLAND_FRAME if moving else NO_MSG).tooltip(says)]  # (the document, the GPU and what's happening, in one place: D-255)
        if self.starter.has_tour() and self.story.phase == STORY_READY and self.win_w >= 900:  # (always in sight: the way back to the story)
            island.insert(0, Button("Walkthrough", STORY_MSG + SP_RESTART, SUBTLE, icon="play").tag("walkthrough").tooltip("Start the walkthrough again"))
        return island^

    def video_overlays(self) -> List[View]:
        """The video card's Analyze popover, Make a reel dialog and the Query dialog (each only while open)."""
        var out = List[View]()
        if self.screen != SHEET:
            return out^
        if 0 <= self.analyze_card < len(self.media):
            var items = List[View]()
            var names = analyzer_names()
            for i in range(len(names)):
                items.append(VStack(Button(names[i], ANALYZE_WITH + i, SUBTLE, icon="zap" if i == 0 else ("route" if analyzer_needs_log(i) else "layout-grid")).fill().align(START),
                                    Text(analyzer_note(i), CAPTION).max_width(340), spacing=2).align(START))
            var vpath = self.media.cards[self.analyze_card].path
            if len(self.tracks) > 0:  # (the log that puts the rows on the map: the one in step with this video, or pick one)
                var logs = List[String]()
                var at = 0
                for j in range(len(self.tracks)):
                    logs.append(self.tracks.cards[j].name)
                    if self.tracks.cards[j].video == vpath:
                        at = j
                items.append(HStack(Text("Log", CAPTION).width(40), Dropdown(logs, at, ANALYZE_LOG).tag("analyze-log").label("Log"), spacing=8).align(CENTER))
            else:
                items.append(Text("Assets & defects needs the flight's log: Insert > Table… a CSV with t, lat and lon.", CAPTION).max_width(340))
            items.append(Text("Runs on your GPU, frame by frame, in the background. Classic vision (colour, motion, printed codes) for now: a model plugs into the same slot.", CAPTION).max_width(340))
            var n = self.video_number(self.analyze_card)
            out.append(Popover("analyze" + ("" if n == 0 else "-" + String(n + 1)), "Analyze", VStack(items^, spacing=10).align(START), on_close=ANALYZE_CLOSE))
        if 0 <= self.reel_card < len(self.media):
            ref c = self.media.cards[self.reel_card]
            var parts = List[View]()
            var flags = self.reel_flags()
            if self.video.found_path != c.path or len(flags) == 0:
                parts.append(Text("Analyze " + c.title() + " first: a reel keeps the frames where a column of its rows is true.", CAPTION))
                parts.append(HStack(Spacer(), Button("Cancel", REEL_CLOSE), spacing=10).fill())
            else:
                var at = self.found_sheet_index()
                var names = List[String]()
                for f in flags:
                    names.append(self.frame.name(f) if at == -1 else self.tables.cards[at].sheet.name(f))
                var labels = List[String]()
                for ch in self.reel_captions:
                    labels.append(ch[0])
                parts.append(Text("The frames where a column of " + (self.table_title if at == -1 else self.found_table) + " is true, cut into one video.", CAPTION))
                parts.append(HStack(Text("Keep frames where", CAPTION).width(150), Dropdown(names, min(self.reel_flag, len(names) - 1), REEL_FLAG).tag("reel-where").label("Keep frames where"), spacing=10).align(CENTER))
                parts.append(HStack(Text("Caption", CAPTION).width(150), Dropdown(labels, min(self.reel_caption, len(labels) - 1), REEL_CAPTION).tag("reel-caption").label("Caption"), spacing=10).align(CENTER))
                parts.append(Toggle("Blur faces", self.reel_blur, REEL_BLUR).tag("reel-blur-faces"))
                parts.append(HStack(Text("Saved as " + file_stem(c.path) + "-reel.mp4 in your documents", CAPTION), Spacer(), Button("Cancel", REEL_CLOSE),
                                    Button("Make reel", REEL_GO, PROMINENT, icon="video").tag("reel-make"), spacing=10).fill().align(CENTER))
            out.append(Dialog("Make a reel", VStack(parts^, spacing=14).align(START), on_close=REEL_CLOSE, width=520))
        if self.query_open:
            var names = String(sql_name(self.name)) if self.has_table else String("")
            for k in range(len(self.tables)):
                names += (", " if names != "" else "") + sql_name(self.tables.cards[k].name)
            out.append(Dialog("Query", VStack(
                Text("SQL over this sheet's tables: " + names + ". Joins, IN and NOT IN, subqueries, WITH; FROM a JOIN LINKED: the joins its links imply.", CAPTION),
                TextField(self.query_ask, "Ask in words (optional): taught with the SQL below, asked again it runs it", on_change=ASK_TEXT, on_submit=QUERY_RUN).fill().tag("ask")
                    .label("Ask in words").tooltip("A question in words: with SQL below, the app learns that the question means it; alone, it runs what it learned"),
                TextArea(self.query_text, "SELECT … FROM …", QUERY_TEXT, height=110).fill().tag("sql"),
                HStack(Text("Answer as", CAPTION), TextField(self.query_name, "Query 1", on_change=QUERY_NAME, on_submit=QUERY_RUN).width(200).tag("query-name"),
                       Spacer(), Button("Cancel", QUERY_CLOSE), Button("Run", QUERY_RUN, PROMINENT, icon="play").tag("run-query"), spacing=10).fill().align(CENTER),
                Text(self.query_said, CAPTION).tone(TONE_WARN).tag("query-said") if self.query_said != "" else Spacer(),
                spacing=12).align(START).fill(), on_close=QUERY_CLOSE, width=640))
        if self.script.open:
            out.append(self.script.view(self.script_names()))
        if self.compare_open:
            var pl = self.place_tables()
            var names = List[String]()
            for ref x in pl:
                names.append(x[0])
            var parts = List[View]()
            if len(names) < 2:
                parts.append(Text("Analyze two flights with Assets & defects (inspection preset) first: each gives a places table.", CAPTION).max_width(440))
            else:
                parts.append(Text("Each asset of the later flight, matched to the earlier one's within " + fixed(Float64(DRONE_MATCH_M), 0) + " m: the ones with a new defect, or a bigger one, become the worse table.", CAPTION).max_width(480))
                parts.append(HStack(Text("Earlier flight", CAPTION).width(120), Dropdown(names, min(self.compare_a, len(names) - 1), COMPARE_A).tag("compare-earlier").label("Earlier flight"), spacing=10).align(CENTER))
                parts.append(HStack(Text("Later flight", CAPTION).width(120), Dropdown(names, min(self.compare_b, len(names) - 1), COMPARE_B).tag("compare-later").label("Later flight"), spacing=10).align(CENTER))
            parts.append(HStack(Spacer(), Button("Cancel", COMPARE_CLOSE), Button("Compare", COMPARE_GO, PROMINENT, icon="chart").tag("compare-go"), spacing=10).fill().align(CENTER))
            out.append(Dialog("Compare inspections", VStack(parts^, spacing=14).align(START), on_close=COMPARE_CLOSE, width=540))
        return out^

    def context_menu(self) -> View:
        """The column's menu, open over the grid where the right click was."""
        var col = self.ctx_col
        var numeric = self.frame.kind(col) == INT or self.frame.kind(col) == DECIMAL
        var style = self.frame.format_of(col).style
        var edits = True
        var items: List[View] = [
            Item("Sort smallest first", SORT_ASC, icon="sort", disabled=not edits), Item("Sort largest first", SORT_DESC, disabled=not edits), Separator(),
            Submenu("Format as", [Item("Number", FMT_NUMBER, checked=style == NUMBER), Item("Currency", FMT_CURRENCY, checked=style == CURRENCY),
                                  Item("Percent", FMT_PERCENT, checked=style == PERCENT)], icon="format").copy() if numeric else Item("Format as", NO_MSG, icon="format", disabled=True),
            Separator(), Item("Insert formula column", NEW_FORMULA, icon="formula", disabled=not edits), Item("Add row", ADD_ROW, icon="row-plus", disabled=not edits)]
        if self.row_in_bag():
            items.append(Separator())
            for v in self.hand_items():
                items.append(v.copy())
        return ContextMenu("grid", self.ctx_x, self.ctx_y, items, on_close=MENU_CLOSE)

    def overlays(self) -> List[View]:
        """What floats over the screen right now: a dialog, the toast, ƒx's popover (each is in the view only while open)."""
        var out = List[View]()
        if self.screen == SHEET and self.story.phase == STORY_READY and self.story.showing(self.starter):
            out.append(self.story_stop())
        if self.unread_open and self.screen == SHEET:
            out.append(self.unread_dialog())
        if self.hand_open and (self.knows_bags() or self.knows_episodes()):
            out.append(self.hand_popover())
        if self.addm.open:  # (Add a model: paste, the line before any download, progress, the answer, run on all)
            out.append(Dialog("Add a model", VStack(self.addm.view(find_plugins(), self.frame.rows(), 0), spacing=12).fill().align(START),
                              on_close=ADD_MODEL_MSG + 7, width=640))
        if self.pub.open:
            out.append(self.pub.view())
        if self.settings_open:
            out.append(Dialog("Settings", VStack(
                Text("Appearance", HEADLINE), Text("Liquid theme — Dark by default.", CAPTION),
                Segmented(materialize[APPEARANCES](), self.appearance_mode, APPEARANCE).tag("appearance"),
                Divider().fill(),
                Checkbox("Show GPU timings in the status bar", self.show_timings, TIMINGS),
                Checkbox("Open the inspector with a sheet", self.keep_panels, KEEP_INSPECTOR),
                HStack(Text("Kept in settings.txt in your config folder, so every launch looks the same.", CAPTION), Spacer(), Button("Done", SETTINGS_CLOSE, PROMINENT), spacing=10).fill().align(CENTER),
                spacing=12).align(START), on_close=SETTINGS_CLOSE))
        if self.inserting == OBJ_TABLE and self.screen == SHEET:
            out.append(Dialog("Add a table", VStack(
                Text("A CSV or Parquet file beside your table: join it, query it, export it. Your table stays as it is.", CAPTION),
                HStack(Spacer(), Button("Cancel", INSERT_CLOSE),
                       FilePicker("Choose a table…", PICK_TABLE, style=PROMINENT, icon="table", accept=".csv,.tsv,.txt,.parquet").tag("choose-table"), spacing=10).fill().align(CENTER),
                spacing=14).align(START), on_close=INSERT_CLOSE, width=440))
        for v in self.video_overlays():
            out.append(v.copy())
        if (self.inserting == OBJ_VIDEO or self.inserting == OBJ_IMAGE) and self.screen == SHEET:
            var video = self.inserting == OBJ_VIDEO
            out.append(Dialog("Insert a video" if video else "Insert a picture", VStack(
                Text(("A video plays on the sheet beside your data: play, pause and scrub it, or let an agent do it." if video
                      else "A picture sits on the sheet like a chart: move it by its title, resize it by its corner."), CAPTION),
                HStack(Spacer(), Button("Cancel", INSERT_CLOSE),
                       FilePicker("Choose a video…" if video else "Choose a picture…", PICK, style=PROMINENT, icon="video" if video else "image",
                                  accept=VIDEO_TYPES if video else IMAGE_TYPES), spacing=10).fill().align(CENTER),
                spacing=14).align(START), on_close=INSERT_CLOSE, width=440))
        if self.about_open:
            out.append(Dialog("About omxplorer", VStack(
                Text("omxplorer", TITLE).tone(TONE_ACCENT), Text("open data, shape it, report on it, on your GPU", CAPTION),
                Text(self.gpu_chip(), CAPTION).tone(TONE_GOOD),
                Text("One readable language, from button to kernel.", HEADLINE),
                Text("Written once in Mojo with omxcode: the same app, the same look, on Linux, the web, Mac, iPhone and Android.", CAPTION),
                HStack(Spacer(), Button("Done", ABOUT_CLOSE, PROMINENT), spacing=10).fill(),
                spacing=10).align(START), on_close=ABOUT_CLOSE, width=480))
        if self.picking != 0 and self.screen == SHEET:
            var fill = self.picking == PICK_FILL
            var names = String("Automatic") if not fill else String("None")
            for n in materialize[SWATCH_NAMES]():
                names += " · " + n
            out.append(Popover("fill" if fill else "text-colour", "Fill colour" if fill else "Text colour", VStack(
                SwatchPicker(SWATCH_CANVAS, self.version, SWATCH), Text(names, CAPTION), spacing=6).align(START), on_close=PICK_CLOSE))
        if self.help_open:
            out.append(Popover("formula-bar", "Formulas", VStack(
                Text("A formula makes a whole column from other columns: margin = revenue - cost", CAPTION),
                Text("+  −  ×  ÷  //  %   and parentheses", CAPTION), Text("min(a, b)   max(a, b)   −a", CAPTION),
                Text("Money keeps its decimals; division rounds the way the column does.", CAPTION), spacing=6).align(START).max_width(420), on_close=HELP_CLOSE))
        if self.word_ref >= 0 and self.has_chart(self.word_ref):  # a chart word's choices, attached to the word
            var c = self.chart_of(self.word_ref)
            var sj = self.tile_sheet_index(self.tiles[self.word_ref - TILE_REF].source) if self.word_ref >= TILE_REF else -1
            if sj != -2:
                var rows = List[View]()
                var now = chosen(c, self.tables.cards[sj].sheet, self.word_slot) if sj >= 0 else chosen(c, self.frame, self.word_slot)
                var choices = chart_choices(c, self.tables.cards[sj].sheet, self.word_slot) if sj >= 0 else chart_choices(c, self.frame, self.word_slot)
                for k in range(min(len(choices), 60)):
                    rows.append(Button(choices[k], CHOICE + k, SUBTLE, icon="check" if k == now else "").fill().align(START).tag("choice"))
                out.append(Popover("word-" + String(self.word_ref) + "-" + String(self.word_slot), materialize[SLOT_NAMES]()[self.word_slot],
                                   VStack(rows^, spacing=2).align(STRETCH).max_width(260), on_close=WORD_CLOSE))
        if self.panel_open:
            out.append(Popover("island", "Activity", self.island_panel(), on_close=PANEL_CLOSE))
        return out^

    def island_panel(self) -> View:
        """The island opened: the document, what's running now, Recent (with times, Undo on the undoable) and Device
        (the GPU and the last queries' times)."""
        var parts = List[View]()
        if self.has_table:
            parts.append(Text("Document", HEADLINE))
            parts.append(Row("Name", Text(self.sheet_name)))
            parts.append(Row("Rows", Text(grouped(self.frame.rows()))))
            parts.append(Row("Columns", Text(String(self.frame.columns()))))
        if self.charts.running():
            parts.append(Text("Now", HEADLINE))
            parts.append(Text(object_title(self.charts.spec, self.frame) + " · " + String(Int(self.charts.share() * 100)) + "% · " + fixed(self.charts.seconds(), 1) + " s", CAPTION).tag("island-now"))
        parts.append(Text("Recent", HEADLINE))
        if len(self.ops) == 0:
            parts.append(Text("Nothing yet: queries, edits and results show here", CAPTION))
        var shown = 0
        var k = len(self.ops) - 1
        while k >= 0 and shown < 8:
            var op = self.ops[k].copy()
            var line: List[View] = [Text(op[0], CAPTION), Spacer()]
            if op[1] != "":
                line.append(Text(op[1], CAPTION).tone(TONE_ACCENT))
            if op[2] != NO_MSG and k == len(self.ops) - 1:
                line.append(Button("Undo", op[2], SUBTLE))
            parts.append(HStack(line^, spacing=8).fill().align(CENTER).tag("recent"))
            shown += 1
            k -= 1
        parts.append(Text("Device", HEADLINE))
        parts.append(Row("Runs on", Text(self.frame.device_name if self.frame.device else "CPU")))
        if len(self.timings) > 0:
            var sorted_ms = self.timings.copy()
            sort(sorted_ms)
            var p50 = sorted_ms[len(sorted_ms) // 2]
            var p95 = sorted_ms[min(len(sorted_ms) - 1, Int(Float64(len(sorted_ms)) * 0.95))]
            var last = String("")
            for v in self.timings:
                last += (" · " if last != "" else "") + fixed(shown_ms(v), 1)
            parts.append(Row("Last " + String(len(self.timings)), Text(last + " ms", CAPTION)))
            parts.append(Row("p50 · p95", Text(fixed(shown_ms(p50), 1) + " ms · " + fixed(shown_ms(p95), 1) + " ms").tag("island-p50")))
        return VStack(parts^, spacing=8).align(STRETCH).width(380)

    def ribbon_h(self) -> Int:
        """The ribbon's height: tab row + band when pinned, or tab row only when unpinned (reclaims ~78pt)."""
        if not self.ribbon_pinned:
            return RIBBON_HEAD_H + 1
        return RIBBON_HEAD_H + (RIBBON_BAND_COMPACT_H if self.win_w < COMPACT_W else RIBBON_BAND_H) + RIBBON_PAD_H

    def ribbon_tabs(self) -> List[RibbonTab]:
        """Three top-level destination tabs (Data · Queries · Report), each owning one clean contextual band.
        Cell/column formatting and detailed properties live in the right-hand Inspector."""
        var files: List[RibbonTool] = [
            ribbon_picker("Open", "import", PICK, self.open_types(), "Open a CSV, Parquet, .omx, video or picture"),
            ribbon_picker("Table", "table", PICK_TABLE, ".csv,.tsv,.txt,.parquet", "Add a CSV or Parquet file as a Data tab", tag="insert-table"),
            ribbon_tool("Video", "video", INSERT_VIDEO, "Insert a linked video"),
        ]
        if not self.away():
            files.insert(2, ribbon_picker("Bags", "route", FLEET_PICK, "folder", "Open a folder of ROS 2 bags, or a LeRobot dataset, as a fleet", tag="open-bags-tool"))
        if not self.public:
            files.append(ribbon_picker("Docs", "file", PICK_DOCS, "folder,.pdf", "Insert a folder of PDFs (OCR)", tag="insert-documents"))
        var explore: List[RibbonTool] = [
            ribbon_tool("Sort", "sort", SORT, "Sort by the selected column; again to flip", on=self.grid.sort_col >= 0),
            ribbon_tool("Formula", "formula", NEW_FORMULA, "Add a formula column", on=self.formula_open),
            ribbon_tool("Chart", "chart-bar", INSERT_CHART, "Add a chart of the selected column (Ctrl+Shift+C)"),
            ribbon_tool("Pivot", "pivot", INSERT_PIVOT, "Add a pivot table (Ctrl+Shift+P)"),
        ]
        var mark_label = "Marked ★" if self.is_row_marked(self.grid.cur_row) else "Mark ★"
        var links_tip = "Links on this workbook (" + String(len(self.links)) + "): inspect, unlink, set time offset"
        var triage: List[RibbonTool] = [
            ribbon_tool(mark_label, "sparkles", MARK_ROW, "Mark/unmark current row for triage (Ctrl+M)", on=self.is_row_marked(self.grid.cur_row), tag="mark-row"),
            ribbon_tool("Next ★", "arrow-right", NEXT_MARKED, "Jump to the next marked row and sync video/signals (Ctrl+Shift+M · Prev: Ctrl+Alt+M)", tag="next-marked-tool"),
            ribbon_tool("Links", "share", LINKS_TOGGLE, links_tip, on=self.links_open),
            ribbon_tool("Sidecar", "layout-grid", SIDECAR_TOGGLE, "Show or hide the docked linked sidecar (Ctrl+Shift+S)", on=self.sidecar.is_open(), tag="sidecar-toggle"),
        ]
        var plain = self.inspector_open and not self.links_open and not self.story.inspector_open and not self.learn.open
        var tools: List[RibbonTool] = [
            ribbon_tool("Inspector", "sliders-horizontal", TOGGLE_INSPECTOR, "Format cells, columns, and chart settings (Ctrl+Shift+I)", on=plain),
            ribbon_tool("Learn", "sparkles", LEARN_TOGGLE, "Teach a column by example", on=self.learn.open),
            ribbon_tool("Models", "brain", ADD_MODEL_OPEN, "Run a model on rows or frames", on=self.addm.open),
        ]
        var data_groups: List[RibbonGroup] = [
            ribbon_group("Import", files^),
            ribbon_group("Explore", explore^),
            ribbon_group("Triage", triage^),
            ribbon_group("Inspect & AI", tools^),
        ]
        var qtools: List[RibbonTool] = [
            ribbon_tool("New query", "plus", QB_MSG + QB_NEW, "Add a new saved SQL query"),
            ribbon_tool("Run", "play", QB_MSG + QB_RUN, "Run the active SQL query (Ctrl+Enter)"),
            ribbon_tool("Open as Tab", "table", QB_MSG + QB_PROMOTE, "Promote result to a full-bleed Data tab"),
            ribbon_tool("Snapshot", "copy", QB_MSG + QB_SNAPSHOT, "Freeze an independent copy as a Data tab"),
            ribbon_tool("To Report", "chart-bar", QB_MSG + QB_TO_REPORT, "Send this query result to Report as a data source"),
        ]
        if not self.public:
            qtools.append(ribbon_tool("Script", "terminal", SCRIPT_OPEN, "Multi-statement SQL/video script", on=self.script.open))
        var query_groups: List[RibbonGroup] = [ribbon_group("SQL Workbook", qtools^)]
        var rtiles = List[RibbonTool]()
        for t in self.report_tools():
            rtiles.append(ribbon_tool(t.title, t.icon, t.message, t.tip))
        var report_groups: List[RibbonGroup] = [
            ribbon_group("Tiles", rtiles^, self.report_controls()),
            ribbon_group("Filter", [], self.filter_controls()),
            ribbon_group("Inspect", [ribbon_tool("Inspector", "sliders-horizontal", TOGGLE_INSPECTOR, "Edit selected chart or report settings (Ctrl+Shift+I)", on=plain)]),
        ]
        return [ribbon_tab("Data", data_groups^), ribbon_tab("Queries", query_groups^), ribbon_tab("Report", report_groups^)]

    def canvas_tools(self) -> List[RibbonTool]:
        """View ▸ Canvas: Tidy, and the zoom where the host draws the canvas zoomed (mojoui.freeboard.HOST_ZOOMS)."""
        var out: List[RibbonTool] = [ribbon_tool("Tidy", "layout-grid", ARRANGE + ACT_TIDY, "Tile the cards side by side, nothing overlapping (Super+T or Alt+T)")]
        if HOST_ZOOMS:
            out.append(ribbon_tool("Zoom out", "zoom", ARRANGE + ACT_ZOOM_OUT, "See more of the canvas (Ctrl+- or Ctrl+wheel)"))
            out.append(ribbon_tool("Actual size", "square", ARRANGE + ACT_ZOOM_RESET, "Back to 100 % (Ctrl+0)"))
        return out^

    def ribbon(self) -> View:
        """The 3-tab destination ribbon (Data · Queries · Report): mark, File menu, 3 tabs, icon-only pin, status island."""
        var tabs = self.ribbon_tabs()
        var at = self.dest if 0 <= self.dest < len(tabs) else 0
        var mark = HStack(Icon("app-logo", 18), Text("omxplorer", HEADLINE), spacing=6).align(CENTER).tag("app-mark")
        var trailing = List[View]()
        if self.frame.streamed():  # (from disk, editable: D-213)
            trailing.append(Text("Streamed from disk", CAPTION).tone(TONE_ACCENT).tooltip("This file is bigger than memory: its rows are read from disk as they're shown, and your edits are kept beside it until you save").tag("streamed"))
        for v in self.island_views():
            trailing.append(v.copy())
        return Ribbon(tabs, at, RIBBON_TAB, leading=[mark^, self.menus(True)], trailing=trailing, compact=self.win_w < COMPACT_W, pinned=self.ribbon_pinned, on_pin=RIBBON_PIN)

    def format_groups(self, full: Bool) -> List[RibbonGroup]:
        """The format toggles (format_tools) as captioned ribbon groups; `full` (the Format tab) adds automatic alignment."""
        var names: List[String] = ["Font", "Colour", "Align", "Number"]
        var groups = self.format_tools()
        var out = List[RibbonGroup]()
        for k in range(len(groups)):
            var tools = List[RibbonTool]()
            if full and k == 2:
                var at = self.frame.style_of(self.grid.cur_col, self.grid.cur_row).align() if self.grid.cur_col >= 0 else AUTO_ALIGN
                tools.append(ribbon_toggle("Align automatically", "text", STYLE_ALIGN + AUTO_ALIGN, at == AUTO_ALIGN, "Automatic: numbers right, text left", tag="align-auto"))
            for t in groups[k]:
                tools.append(ribbon_toggle(t.title, t.icon, t.message, t.on, t.tip))
            out.append(ribbon_group(names[k], tools^))
        return out^

    def format_tools(self) -> List[List[Tool]]:
        """Excel's Home tab, in small toggles: font, colours, alignment, number. Each shows the selection's state."""
        var col = self.grid.cur_col
        var st = self.frame.style_of(col, self.grid.cur_row) if col >= 0 else CellStyle()
        var number = self.frame.format_of(col).style if col >= 0 else AUTO
        var target = "the selected cell" if self.grid.cur_row >= 0 else "the selected column"
        var font: List[Tool] = [Tool("Bold", "bold", STYLE_BOLD, st.bold(), "Bold: " + target + " (Ctrl+B)"),
                                Tool("Italic", "italic", STYLE_ITALIC, st.italic(), "Italic (Ctrl+I)"),
                                Tool("Underline", "underline", STYLE_UNDERLINE, st.underline(), "Underline (Ctrl+U)"),
                                Tool("Strikethrough", "strikethrough", STYLE_STRIKE, st.strike(), "Strikethrough (Ctrl+5)")]
        var colours: List[Tool] = [Tool("Text colour", "text-colour", PICK_INK, st.ink() > 0 or self.picking == PICK_INK, "Text colour: " + swatch_name(st.ink())),
                                   Tool("Fill colour", "fill", PICK_FILL, st.fill() > 0 or self.picking == PICK_FILL, "Fill: " + (swatch_name(st.fill()) if st.fill() > 0 else "none"))]
        var align: List[Tool] = [Tool("Align left", "align-left", STYLE_ALIGN + ALIGN_LEFT, st.align() == ALIGN_LEFT, "Align left"),
                                 Tool("Align centre", "align-center", STYLE_ALIGN + ALIGN_CENTRE, st.align() == ALIGN_CENTRE, "Centre"),
                                 Tool("Align right", "align-right", STYLE_ALIGN + ALIGN_RIGHT, st.align() == ALIGN_RIGHT, "Align right")]
        var numbers: List[Tool] = [Tool("Currency", "currency", FMT_CURRENCY, number == CURRENCY, "Currency: the whole column (again: automatic)"),
                                   Tool("Percent", "percent", FMT_PERCENT, number == PERCENT, "Percent: the whole column (again: automatic)"),
                                   Tool("Fewer decimals", "decimals-less", DECIMALS_LESS, False, "One decimal place fewer: the whole column"),
                                   Tool("More decimals", "decimals-more", DECIMALS_MORE, False, "One decimal place more: the whole column"),
                                   Tool("Clear formatting", "clear-format", CLEAR_FORMAT, False, "Back to plain: " + target)]
        return [font^, colours^, align^, numbers^]

    def report_tools(self) -> List[Tool]:
        return [Tool("Sum tile", "plus", ADD_TILE + TILE_SUM, False, "A tile with the column's total"),
                Tool("Average tile", "plus", ADD_TILE + TILE_AVERAGE, False, "A tile with the column's average"),
                Tool("Median tile", "plus", ADD_TILE + TILE_MEDIAN, False, "A tile with the column's middle value"),
                Tool("Distinct tile", "plus", ADD_TILE + TILE_DISTINCT, False, "A tile with how many different values the column holds (text too)"),
                Tool("Count tile", "plus", ADD_TILE + TILE_COUNT, False, "A tile with the number of rows"),
                Tool("Chart tile", "chart-bar", ADD_TILE + TILE_CHART, False, "A chart of the column by group")]

    def report_controls(self) -> List[View]:
        """Before the Report's tile tools: source table/query picker + column picker for new tiles."""
        var sidx = self.report_source_clamped()
        var out = List[View]()
        var compact = self.win_w < COMPACT_W  # (a narrow toolbar: short labels, never two lines)
        if len(self.tables) > 0:
            out.append(HStack(Text("From" if compact else "Source", CAPTION), Dropdown(self.source_names(), sidx, REPORT_SOURCE).tag("report-source").tooltip("Which table or query result new tiles read from"), spacing=6).align(CENTER))
        var col_names = List[String]()
        if sidx > 0:
            ref sf = self.tables.cards[sidx - 1].sheet
            for c in range(sf.columns()):
                col_names.append(sf.name(c))
        else:
            for c in range(self.frame.columns()):
                col_names.append(self.frame.name(c))
        var cur_col = max(0, min(self.report_col, max(0, len(col_names) - 1)))
        out.append(HStack(Text("Of" if compact else "Tiles of", CAPTION), Dropdown(col_names^, cur_col, REPORT_COL).tag("tiles-of").tooltip("The column new tiles add up, average or count"), spacing=6).align(CENTER))
        return out^

    def filter_controls(self) -> List[View]:
        var texts = self.texts()
        var cols = List[String]()
        cols.append("Every row")
        for c in texts:
            cols.append(self.frame.name(c))
        var at_col = 0
        for k in range(len(texts)):
            if texts[k] == self.filter.col:
                at_col = k + 1
        var out = List[View]()
        out.append(HStack(Text("Filter" if self.win_w < COMPACT_W else "Filter · every tile", CAPTION), Dropdown(cols, at_col, FILTER_COL).tag("filter-column").tooltip("The rows every tile reads"), spacing=6).align(CENTER))
        if self.filter.col >= 0:
            var values = List[String]()
            for code in range(groups_of(self.frame, self.filter.col)):
                values.append(self.frame.text_of(self.filter.col, Int64(code)))
            out.append(HStack(Text("is", CAPTION), Dropdown(values, self.filter.code, FILTER_VALUE).tag("filter-value").label("Filter value"), spacing=6).align(CENTER))
        return out^

    def report_inspector(self) -> View:
        """The Report's inspector: the chart tile being edited (its sentence and pages), else where the Report's numbers
        come from (the tiles and the filter are in the toolbar)."""
        if self.asking >= TILE_REF and self.has_chart(self.asking):
            var one: List[String] = ["Chart"]
            return Inspector(one, 0, NO_MSG, self.chart_inspector(self.asking), INSPECTOR_W, on_close=DOCK_CLOSE)
        var sections = List[View]()
        var data = List[View]()
        data.append(Row("Source", Text(self.sheet_name)))
        data.append(Row("Rows", Text(grouped(self.frame.rows()))))
        data.append(Row("Filter", Text(self.filter.words(self.frame), CAPTION)))
        data.append(Text("Edits in the table show here at once. Add tiles and set the filter in the toolbar.", CAPTION))
        sections.append(Section("Data", data))
        var tabs: List[String] = [self.report_name]
        return Inspector(tabs, 0, NO_MSG, sections, INSPECTOR_W, on_close=DOCK_CLOSE)

    def chart_inspector(self, cref: Int) -> List[View]:
        """A chart's inspector: resolves the chart's source sheet (primary or query result) without copying."""
        var sj = self.tile_sheet_index(self.tiles[cref - TILE_REF].source) if cref >= TILE_REF else -1
        if sj == -2:
            return [Section("Chart", [Text("Source '" + self.tiles[cref - TILE_REF].source + "' was closed.", CAPTION)])]
        if sj >= 0:
            return self.chart_inspector_for(cref, self.tables.cards[sj].sheet, self.tables.cards[sj].name)
        return self.chart_inspector_for(cref, self.frame, self.sheet_name)

    def chart_inspector_for(self, cref: Int, f: Sheet, src_label: String) -> List[View]:
        """A chart's inspector over its resolved sheet `f`."""
        var c = self.chart_of(cref)
        if self.insp_page == 1:
            var nums = number_columns(f)
            var at_value = 0
            for k in range(len(nums)):
                if nums[k] == c.value:
                    at_value = k
            var groups = chart_choices(c, f, SLOT_GROUP)
            var at_group = max(chosen(c, f, SLOT_GROUP), 0)
            return InspectorPage("Data", PAGE, [
                Section("Combine", [Segmented(materialize[COMBINES](), c.combine, INSP_SET + SLOT_COMBINE).fill()]),
                Section("Value", [Dropdown(column_names(f, nums), at_value, INSP_SET + SLOT_VALUE).fill(),
                                  Text("Count reads rows: the value doesn't matter to it" if c.combine == COMBINE_COUNT else "Numbers and formula columns", CAPTION)]),
                Section("Group by", [Dropdown(groups, at_group, INSP_SET + SLOT_GROUP).fill()])])
        if self.insp_page == 2:
            var tops = materialize[TOPS]()
            var at_top = 0
            for k in range(len(tops)):
                if tops[k] == c.top:
                    at_top = k
            var shows: List[String] = ["All", "Top 3", "Top 5", "Top 10"]
            return InspectorPage("Order", PAGE, [
                Section("Order", [Dropdown(materialize[ORDERS](), c.order, INSP_SET + SLOT_ORDER).fill()]),
                Section("Show", [Segmented(shows, at_top, INSP_SET + SLOT_TOP).fill()])])
        if self.insp_page == 3:
            var at = max(chosen(c, f, SLOT_FILTER), 0)
            var note = String("The Report's filter applies too: ") + self.filter.words(f) if cref >= TILE_REF else String("Only these rows are added up")
            var ncol = c.num_col if c.num_col >= 0 else c.value
            var kinds = materialize[NUM_KINDS]()
            var kind_at = c.num_op if c.num_col >= 0 else 0  # (NUM_* in NUM_KINDS's order)
            var nums = List[View]()
            nums.append(Dropdown(kinds, kind_at, NUM_PICK).fill().tag("num-kind").label("Number filter"))
            if kind_at != NUM_ANY:
                var lo = f.format_value(ncol, Int64(c.num_lo), total=True)
                var hi = f.format_value(ncol, Int64(c.num_hi), total=True)
                if kind_at == NUM_OVER or kind_at == NUM_AT_LEAST or kind_at == NUM_BETWEEN:
                    nums.append(TextField(lo, "From", on_submit=NUM_LO).fill().tag("num-lo"))
                if kind_at == NUM_UNDER or kind_at == NUM_AT_MOST or kind_at == NUM_BETWEEN:
                    nums.append(TextField(hi, "To", on_submit=NUM_HI).fill().tag("num-hi"))
            nums.append(Text("On " + f.name(ncol) + ": type a value and press Return", CAPTION))
            return InspectorPage("Rows", PAGE, [Section("Rows", [Dropdown(chart_choices(c, f, SLOT_FILTER), at, INSP_SET + SLOT_FILTER).fill(), Text(note, CAPTION)]),
                                                Section(f.name(ncol), nums)])
        if self.insp_page == 4:
            var marks: List[String] = ["Bars", "Line"]
            return InspectorPage("Style", PAGE, [Section("As", [Segmented(marks, 1 if c.style == CHART_LINE else 0, INSP_SET + SLOT_MARK).fill()])])
        var head = List[View]()
        head.append(Text(chart_sentence(c, f), HEADLINE).tag("chart-sentence"))
        head.append(Text("Tap a coloured word in the chart's title, ask in its field, or open a part below. Follows edits to " + self.sheet_name + ".", CAPTION))
        var rows = List[View]()
        rows.append(NavRow("Data", slot_text(c, f, SLOT_COMBINE) + " of " + slot_text(c, f, SLOT_VALUE) + " · by " + slot_text(c, f, SLOT_GROUP), PAGE + 1, icon="formula"))
        rows.append(NavRow("Order", slot_text(c, f, SLOT_ORDER) + " · " + slot_text(c, f, SLOT_TOP), PAGE + 2, icon="sort"))
        rows.append(NavRow("Rows", slot_text(c, f, SLOT_FILTER), PAGE + 3, icon="filter-off"))
        rows.append(NavRow("Style", slot_text(c, f, SLOT_MARK), PAGE + 4, icon="chart-bar"))
        return [Section("Chart", head), Section("Parts", rows)]

    def object_inspector(self) -> List[View]:
        """The selected chart's or pivot's settings."""
        var sections = List[View]()
        ref o = self.objects[self.active]
        var source = o.source  # (a pivot's dropdowns show what was last chosen, which a job may still be computing)
        var value = o.value
        var group = o.group
        var across_col = o.across
        if o.kind == OBJ_PIVOT:
            var asked = self.charts.wanted(self.active)
            if asked:
                source = asked.value().source
                value = asked.value().value
                group = asked.value().group
                across_col = asked.value().across
        var j = self.tables.named(source) if source != "" else -1  # (a pivot of a table card: its columns)
        var shown = self.tables.named(o.source) if o.source != "" else -1  # (the title is of what the card shows)
        var nums = number_columns(self.tables.cards[j].sheet) if j >= 0 else self.numbers()
        var texts = text_columns(self.tables.cards[j].sheet) if j >= 0 else self.texts()
        var names_n = column_names(self.tables.cards[j].sheet, nums) if j >= 0 else self.names_of(nums)
        var names_t = column_names(self.tables.cards[j].sheet, texts) if j >= 0 else self.names_of(texts)
        var head = List[View]()
        head.append(Text(object_title(o, self.tables.cards[shown].sheet) if shown >= 0 else object_title(o, self.frame), HEADLINE))
        head.append(Text("Follows edits to " + (o.source if shown >= 0 else self.sheet_name) + ".", CAPTION))  # (its time is on the card, once)
        sections.append(Section("Chart" if o.kind == OBJ_CHART else "Pivot", head))
        var data = List[View]()
        if o.kind == OBJ_CHART:
            var styles: List[String] = ["Bar", "Line"]
            data.append(Row("Type", Segmented(styles, 1 if o.style == CHART_LINE else 0, CHART_STYLE).tag("chart-type")))
            data.append(Row("Value", Dropdown(self.names_of(nums), self.index_in(nums, o.value), OBJ_VALUE).tag("chart-value")))
            data.append(Row("Group by", Dropdown(chart_choices(o, self.frame, SLOT_GROUP), max(chosen(o, self.frame, SLOT_GROUP), 0), OBJ_GROUP).tag("chart-group")))  # (the sentence's choices: a date's month too)
        else:
            var across = List[String]()
            across.append("None")
            for name in names_t:
                across.append(name)
            if len(self.tables) > 0:  # (which table it reads: the sheet's own, or a card)
                var sources = List[String]()
                sources.append(self.sheet_name)
                for k in range(len(self.tables)):
                    sources.append(self.tables.cards[k].name)
                data.append(Row("Table", Dropdown(sources, j + 1, OBJ_SOURCE).tag("pivot-source")))
            data.append(Row("Value", Dropdown(names_n, self.index_in(nums, value), OBJ_VALUE).tag("pivot-value")))  # (tags: an agent's tool names, not the options' words)
            data.append(Row("Rows", Dropdown(names_t, self.index_in(texts, group), OBJ_GROUP).tag("pivot-rows")))
            data.append(Row("Columns", Dropdown(across, self.index_in(texts, across_col) + 1 if across_col >= 0 else 0, OBJ_ACROSS).tag("pivot-columns")))
        sections.append(Section("Data", data))
        return sections^

    def inspector(self) -> View:
        if self.learn.open:  # (the toolbar's Learn: label rows, Learn, the rule)
            return Inspector(["Learn"], 0, LEARN_TOGGLE, self.learn.view(self.frame.rows(), max(self.grid.cur_row, 0)), INSPECTOR_W, on_close=DOCK_CLOSE)
        if self.story.inspector_open and self.starter.has():  # (the starter's story: its questions, each with its SQL and a Run)
            return Inspector(["Story"], 0, STORY_TOGGLE, self.story.inspector_panel(self.starter), INSPECTOR_W, on_close=DOCK_CLOSE)
        if self.links_open:  # (the toolbar's Links: the sheet's links, their offsets, Unlink)
            return Inspector(["Links"], 0, LINKS_TOGGLE, self.links.panel(), INSPECTOR_W, on_close=DOCK_CLOSE)
        if self.sheet_tab == 1:
            return self.report_inspector()
        var tabs: List[String] = ["Table", "Cell"]
        if 0 <= self.active < len(self.objects):
            tabs.append("Chart" if self.objects[self.active].kind == OBJ_CHART else "Pivot")
            if self.insp_tab == 2:
                if self.objects[self.active].kind == OBJ_CHART:  # (a chart: its sentence and pages, editing the chart being asked about)
                    if self.asking != self.active:
                        return Inspector(tabs, 2, INSP_TAB, self.object_inspector(), INSPECTOR_W, on_close=DOCK_CLOSE)
                    return Inspector(tabs, 2, INSP_TAB, self.chart_inspector(self.active), INSPECTOR_W, on_close=DOCK_CLOSE)
                return Inspector(tabs, 2, INSP_TAB, self.object_inspector(), INSPECTOR_W, on_close=DOCK_CLOSE)
        var sections = List[View]()
        if self.insp_tab == 0:
            var info = List[View]()
            info.append(Row("Name", Text(self.sheet_name)))
            info.append(Row("Rows", Text(grouped(self.frame.rows()))))
            info.append(Row("Columns", Text(String(self.frame.columns()))))
            info.append(Row("From", Text(file_name(self.source) if self.source != "sample" else "the sample", CAPTION)))
            sections.append(Section("Table", info))
            var cols = List[View]()
            for c in range(self.frame.columns()):
                cols.append(Row(self.frame.name(c), Text(kind_name(self.frame.kind(c)) + ("" if self.frame.format_of(c).is_auto() else " · " + self.frame.format_of(c).summary()), CAPTION)))
            sections.append(Section("Columns", cols))
        else:
            var col = self.grid.cur_col
            var f = self.column_format()
            var kind = self.frame.kind(col) if col >= 0 else TEXT
            var head = List[View]()
            head.append(Text((self.frame.name(col) if col >= 0 else "No column") + " · " + kind_name(kind), HEADLINE))
            head.append(Text("A format applies to the whole column: the cells, the totals below, and everything that reads it.", CAPTION))
            sections.append(Section("Column", head))
            var fmt = List[View]()
            if is_dated(kind):
                fmt.append(Dropdown(materialize[DATE_STYLES](), 0 if f.style == AUTO else f.style - DATE_LONG + 1, FORMAT).fill().label("Date format"))
            elif kind == TEXT:
                fmt.append(Text("Text", CAPTION))
            elif kind == BOOL:  # (no decimals or separators: a yes or a no, shown as a pill)
                fmt.append(Text("Yes / No", CAPTION))
            else:
                fmt.append(Dropdown(materialize[NUMBER_STYLES](), f.style, FORMAT).fill().label("Number format"))
                var places = f.decimals if f.decimals >= 0 else (self.frame.scale(col) if kind == DECIMAL else 0)
                fmt.append(Row("Decimals", Stepper(String(places), DECIMALS_LESS, DECIMALS_MORE)))
                fmt.append(Row("Thousands separator", Toggle("", f.thousands, THOUSANDS)))
                fmt.append(Row("Negatives", Segmented(materialize[NEGATIVE_STYLES](), 1 if f.parens else 0, NEGATIVES)))
                if f.style == CURRENCY:
                    var symbols = materialize[SYMBOLS]()
                    var at_symbol = 0
                    for k in range(len(symbols)):
                        if symbols[k] == f.symbol:
                            at_symbol = k
                    fmt.append(Row("Currency", Segmented(symbols, at_symbol, SYMBOL)))
            sections.append(Section("Data format", fmt))
            if len(self.stats) > 0:
                sections.append(Section("Column stats", [StatCards(self.stats)]))
        return Inspector(tabs, min(self.insp_tab, 1), INSP_TAB, sections, INSPECTOR_W, on_close=DOCK_CLOSE)

    def status(self) -> View:
        var items = List[String]()
        if self.public and self.starter.public_note != "":
            items.append(self.starter.public_note.replace("{rows}", grouped(self.frame.rows())))
        var col = self.grid.cur_col
        if self.grid.has_block():
            var b = self.grid.block(self.frame)
            items.append("Selection " + String(b[1] - b[0] + 1) + " rows × " + String(b[3] - b[2] + 1) + " columns")
            for t in self.block_lines:
                items.append(t)
            if self.message != "":
                items.append(self.message)
            return StatusBar(items, (fixed(shown_ms(self.milliseconds), 1) + " ms on " + (self.frame.device_name if self.ran_gpu else "CPU")) if self.show_timings else "")
        if col >= 0 and self.grid.cur_row >= 0:
            items.append("Selection " + self.frame.name(col) + " · row " + grouped(self.grid.cur_row + 1) + " · " + self.frame.display(col, self.grid.cur_row))
        elif col >= 0:
            items.append("Selection column " + self.frame.name(col))
        items.append("Rows " + grouped(self.frame.rows()))
        items.append("Columns " + String(self.frame.columns()))
        if col >= 0 and (self.frame.kind(col) == INT or self.frame.kind(col) == DECIMAL):
            items.append("Sum " + ("—" if self.no_sum else self.frame.format_value(col, Int64(self.sum), total=True)))
            items.append("Average " + ("—" if self.no_sum else self.frame.format_average(col, self.sum, self.count)))
        if self.message != "":
            items.append(self.message)
        if self.frame.read_problem() != "":
            items.append("Couldn't read the file: " + self.frame.read_problem())
        return StatusBar(items, (fixed(shown_ms(self.milliseconds), 1) + " ms on " + (self.frame.device_name if self.ran_gpu else "CPU")) if self.show_timings else "")

    def sheet_width(self) -> Int:
        if self.tour_phone():
            return max(260, self.view_w - 2 * BOARD_PAD)
        var right_w = 0
        if self.inspector_open and not self.tour_focused() and self.dest != DEST_QUERIES:
            right_w = INSPECTOR_W + 1
        elif self.sidecar_right_active():
            right_w = self.sidecar.width + 1
        return max(320, self.win_w - 2 * BOARD_PAD - right_w)

    def sidecar_view(self) -> View:
        """Unified docked linked sidecar: video + synced signals, docs, or sheet charts, dockable Right or Bottom."""
        var tab_names = List[String]()
        var tab_ids = List[Int]()
        if len(self.media) > 0 or len(self.tracks) > 0:
            tab_names.append("Video & Signals" if len(self.media) > 0 and len(self.tracks) > 0 else ("Video" if len(self.media) > 0 else "Signals"))
            tab_ids.append(SC_VIDEO)
        if len(self.docs) > 0:
            tab_names.append("Docs")
            tab_ids.append(SC_DOCS)
        if len(self.objects) > 0:
            tab_names.append("Charts")
            tab_ids.append(SC_CHARTS)
        var active_idx = 0
        var active_id = tab_ids[0] if len(tab_ids) > 0 else SC_VIDEO
        for i in range(len(tab_ids)):
            if tab_ids[i] == self.sidecar.tab:
                active_idx = i
                active_id = tab_ids[i]
                break
        var items = List[View]()
        var horizontal = self.sidecar.dock == DOCK_BOTTOM
        if active_id == SC_VIDEO:
            var tall = max(120, self.sidecar.height - 60)
            var room = self.win_w - (INSPECTOR_W + 1 if self.inspector_open else 0) - 16
            var taken = 0
            for k in range(len(self.media)):
                var mv = self.media.view(k).fill()
                if horizontal:  # (as wide as its picture is at this height: a taller Sidecar is a larger picture)
                    var w = watched_width(self.media.cards[k].width_for(tall), room, len(self.media), len(self.tracks))
                    taken += w + 10
                    items.append(mv^.width(w).height(tall))
                else:  # (one camera at its own shape; several, a strip each)
                    items.append(mv^.height(max(240, self.media.cards[k].height_for(self.sidecar.width - 28)) if len(self.media) == 1 else 240))
            for k in range(len(self.tracks)):
                var tv = self.tracks.view(k, self.version * 100003 + self.track_frame(k)).fill()
                if horizontal:
                    items.append(tv^.width(max(TRACK_LEAST, (room - taken) // len(self.tracks) - 10)).height(max(120, self.sidecar.height - 60)))
                else:
                    items.append(tv^.height(210))
        elif active_id == SC_DOCS:
            for k in range(len(self.docs)):
                var dv = self.docs[k].view().fill()
                items.append(dv^.height(max(120, self.sidecar.height - 60) if horizontal else 360))
        elif active_id == SC_CHARTS:
            for k in range(len(self.objects)):
                var o = self.objects[k].copy()
                o.w = max(240, (self.sidecar.width - 28) if not horizontal else min(480, self.win_w - 60))
                var asked = self.asking == k
                var j = self.tables.named(o.source) if o.source != "" else -1
                var card: View
                if j >= 0:
                    card = object_card(o, self.tables.cards[j].sheet, 10 + k, self.version, OBJ_TAP + k, OBJ_CLOSE + k, OBJ_PICK + k)
                else:
                    card = object_card(o, self.frame, 10 + k, self.version, OBJ_TAP + k, OBJ_CLOSE + k, OBJ_PICK + k, WORD + k * 10, k,
                                       self.lit.copy() if asked else List[Int](), self.ask_views() if asked else List[View](), ASK_H if asked else 0)
                items.append(card^.fill().height(max(120, self.sidecar.height - 60) if horizontal else 310))
        var content = HStack(items^, spacing=10).fill().align(STRETCH) if horizontal else VStack(items^, spacing=10).fill().align(STRETCH)
        var scrolled = Scroll(content^, height=max(110, self.sidecar.height - 48) if horizontal else max(240, self.board_h() + FX_H - 48)).fill().grow()
        var title = "Linked Sidecar"
        var sub = (String(len(self.links)) + " link" + ("s" if len(self.links) != 1 else "")) if len(self.links) > 0 else String("")
        return Sidecar(title, sub, tab_names, active_idx, scrolled^, SIDECAR_TAB, SIDECAR_FLIP, SIDECAR_CLOSE,
                       dock=self.sidecar.dock, width=self.sidecar.width, height=self.sidecar.height,
                       handle_canvas=SIDECAR_HANDLE_CANVAS, on_resize=SIDECAR_RESIZE, handle_version=self.version)

    def queries_view(self) -> View:
        """Dedicated Queries workspace: left query index + schema, right large SQL editor + inline results."""
        var result_view: View
        if 0 <= self.qb.active < len(self.qb.queries):
            var rname = self.qb.queries[self.qb.active].result_table
            var j = self.tables.find(rname) if rname != "" else -1
            if j >= 0:
                result_view = self.tables.view(j, self.version).fill().grow()
            else:
                result_view = Card(Text("Press Run to execute SQL. Results appear here and can be opened as a Data tab, frozen as a Snapshot, or sent to Report.", CAPTION), spacing=8).fill()
        else:
            result_view = Card(Text("Click + New to create a SQL query.", CAPTION), spacing=8).fill()
        return self.qb.view(self.schema_lines(), result_view^, QB_MSG, body_h=self.board_h() + FX_H,
                            side_canvas=QB_SIDE_CANVAS, split_canvas=QB_SPLIT_CANVAS, handle_version=self.version)

    def report_view(self) -> View:
        """The Report tab: multi-source KPI and tappable Sentence chart tiles with jitter-free column widths."""
        var kpis = List[View]()
        var charts = List[View]()
        var first_kpi = True  # (the first figure wears the brand's green)
        var n_charts = 0
        for t in self.tiles:
            if t.kind == TILE_CHART:
                n_charts += 1
        var chart_cols = 2 if n_charts >= 2 else 1
        var page_w = max(320, self.sheet_width() - 12)
        var card_w = max(220, (page_w - 24) // chart_cols - 32)
        var sent_chars = max(20, (card_w - 56) // 9)
        var empty_filter = ReportFilter(-1, 0)
        for k in range(len(self.tiles)):
            ref t = self.tiles[k]
            var sj = self.tile_sheet_index(t.source)
            if sj == -2:
                var gone = VStack(
                    HStack(Text(t.source, HEADLINE), Spacer(), Button("Remove", TILE_CLOSE + k, ICON_ONLY, icon="close"), spacing=8).fill().align(CENTER),
                    Text("Source '" + t.source + "' was closed. Re-run its query or remove this tile.", CAPTION).tone(TONE_WARN),
                    spacing=8).fill()
                if t.kind == TILE_CHART:
                    charts.append(ChartTile([gone^]))
                else:
                    kpis.append(KpiTile(gone^))
                continue
            if t.kind == TILE_CHART:
                var asked = self.asking == TILE_REF + k
                var parts = List[View]()
                if sj >= 0:
                    ref sf = self.tables.cards[sj].sheet
                    var src_sent = max(18, (card_w - 136) // 9)
                    parts.append(HStack(Sentence(chart_words(t.chart, sf, WORD + (TILE_REF + k) * 10, TILE_REF + k, self.lit.copy() if asked else List[Int]()),
                                                 width=src_sent, tag="sentence-" + String(TILE_REF + k)),
                                        Spacer(), Text(t.source, CAPTION).tone(TONE_ACCENT), Button("Remove", TILE_CLOSE + k, ICON_ONLY, icon="close"), spacing=8).fill().align(START))
                    if asked:
                        for v in self.ask_views():
                            parts.append(v.copy())
                    parts.append(Canvas(60 + k, self.version, on_gesture=TILE_TAP + k).fill().height(240))
                    parts.append(Text(readout(t.chart, sf), CAPTION))
                else:
                    parts.append(HStack(Sentence(chart_words(t.chart, self.frame, WORD + (TILE_REF + k) * 10, TILE_REF + k, self.lit.copy() if asked else List[Int]()),
                                                 width=sent_chars, tag="sentence-" + String(TILE_REF + k)),
                                        Spacer(), Button("Remove", TILE_CLOSE + k, ICON_ONLY, icon="close"), spacing=8).fill().align(START))
                    if asked:
                        for v in self.ask_views():
                            parts.append(v.copy())
                    parts.append(Canvas(60 + k, self.version, on_gesture=TILE_TAP + k).fill().height(240))
                    parts.append(Text(readout(t.chart, self.frame), CAPTION))
                charts.append(ChartTile(parts^))
            else:
                if sj >= 0:
                    ref sf = self.tables.cards[sj].sheet
                    kpis.append(KpiTile(kpi_of(t, sf, empty_filter, first_kpi).view(120 + k, self.version, TILE_CLOSE + k, tile_fact(t, sf))))
                else:
                    kpis.append(KpiTile(kpi_of(t, self.frame, self.filter, first_kpi).view(120 + k, self.version, TILE_CLOSE + k, tile_fact(t, self.frame))))
                first_kpi = False
        if len(kpis) > 0:  # (Stitch's report: a dashed card where the next tile goes)
            kpis.append(AddTile("Add a tile from the toolbar"))
        var matched = String("")
        for t in self.tiles:
            if t.kind == TILE_SUM or t.kind == TILE_AVERAGE or t.kind == TILE_COUNT:
                matched = " · " + grouped(t.count) + " of " + grouped(self.frame.rows()) + " rows"
                break
        var ran = " · " + fixed(shown_ms(self.milliseconds), 1) + " ms on " + ("the GPU" if self.ran_gpu else "the CPU") if self.show_timings else String("")
        var facts = String(matched + ran)
        if facts.startswith(" · "):
            var cut = String(facts[byte=len(String(" · ").as_bytes()):])  # (the dot is two bytes: " · " is four)
            facts = cut
        var page = ReportPage(self.report_name, self.sheet_name + " · " + self.filter.words(self.frame), kpis, charts, facts)
        if len(self.tiles) == 0:  # (an empty report says where tiles come from)
            page = VStack(page^, Card(Text("An empty report: pick a Source and column in the toolbar above to add KPI or Chart tiles. Every tile stays live when data or queries update.", CAPTION), spacing=8).fill(), spacing=16).fill().align(START)
        return Scroll(page^.width(page_w).padding(4, 4), height=self.board_h() + FX_H).fill().grow().tag("report-page")

    def sheet_screen(self) -> View:
        var width = self.sheet_width()
        var cell = (self.frame.name(self.grid.cur_col) if self.grid.cur_col >= 0 else "") + (" " + String(self.grid.cur_row + 1) if self.grid.cur_row >= 0 else "")
        var fx = FormulaBar("New column", "", FORMULA_SUBMIT, placeholder="A new column: its name, then its formula", on_help=FX_HELP) if self.formula_open else FormulaBar(cell, self.edit_text, FX_COMMIT, CELL_CANCEL, on_help=FX_HELP)
        var sorted = ("sorted by " + self.frame.name(self.grid.sort_col) + (" ↓" if self.grid.sort_desc else " ↑")) if self.grid.sort_col >= 0 else String("")
        var plays = False  # (a column whose files play in a card: its cells are links, underlined under the pointer, goal 78)
        for p in self.grid.plays:
            if p != "":
                plays = True
        var ed = self.grid.editor_place(self.frame)
        var focused_tour = self.tour_focused()
        var phone_tour = self.tour_phone()
        var area: View
        if not focused_tour and self.dest == DEST_QUERIES:
            area = self.queries_view()
        elif not focused_tour and self.dest == DEST_REPORT:
            area = self.report_view()
        elif not focused_tour:
            # Equal full-bleed Data tabs: active table fills 100% of the workspace (no floating card soup).
            var aidx = self.active_table if self.active_table <= len(self.tables) else 0
            if aidx == 0:
                var full_h = max(TILE_MIN_H, self.board_h())
                var full_grid = Canvas(0, self.version + self.grid.version, on_gesture=GRID, keys=True, scroll_pans=True, hover=plays).fill().height(max(120, full_h - HEADER_H)).tag("grid")
                if plays:
                    full_grid = full_grid^.cursor("pointer" if self.grid.hover_link(self.frame) else "").tooltip(self.grid.hover_tip(self.frame))
                var mark_badge = Text("★ " + String(len(self.marked)) + " marked", CAPTION).tone(TONE_ACCENT) if len(self.marked) > 0 else Text("", CAPTION)
                var head_parts: List[View] = [Text(self.table_title if self.table_title != "" else self.sheet_name, HEADLINE),
                                              Text(grouped(self.frame.rows()) + " rows", CAPTION).tone(TONE_ACCENT), mark_badge^, Spacer(), Text(sorted, CAPTION)]
                for t in self.hand_tools():
                    head_parts.append(t.copy())
                var flat_head = HStack(head_parts^, spacing=12).fill().align(CENTER).height(HEADER_H - 8).padding(0, 8)
                var flat_items = List[View]()
                flat_items.append(VStack(flat_head^, full_grid^.settable("row", 1, Float64(max(self.frame.rows(), 1))).label("Table " + self.sheet_name + ", " + grouped(self.frame.rows()) + " rows"), spacing=6)
                                  .at(0, 0).width(width).height(full_h).tag("table"))
                if ed[2] > 0:
                    flat_items.append(self.grid.editor(self.edit_text, CELL_COMMIT, CELL_CANCEL).at(ed[0], HEADER_H + ed[1]).width(ed[2]).height(30))
                area = Board(flat_items^, width, full_h, clips=True).fill().grow()
            else:
                area = self.tables.view(aidx - 1, self.version, self.hand_tools()).fill().grow().tag("tablecard" + String(aidx - 1))
        else:
            var head = HStack(Text(self.table_title if self.table_title != "" else self.sheet_name, HEADLINE), Text(grouped(self.frame.rows()) + " rows", CAPTION).tone(TONE_ACCENT), Spacer(),
                              Text(sorted, CAPTION), spacing=12).fill().align(CENTER).height(HEADER_H - 8)
            var th = self.table_h()
            var items = List[View]()
            var sheet_grid = Canvas(0, self.version + self.grid.version, on_gesture=GRID, keys=True, scroll_pans=True, hover=plays).fill().height(th - HEADER_H).tag("grid")
            if plays:
                sheet_grid = sheet_grid^.cursor("pointer" if self.grid.hover_link(self.frame) else "").tooltip(self.grid.hover_tip(self.frame))
            items.append(VStack(head, sheet_grid^.settable("row", 1, Float64(max(self.frame.rows(), 1))).label("Table " + self.sheet_name + ", " + grouped(self.frame.rows()) + " rows"), spacing=8)
                         .at(self.table_x, self.table_y).width(self.table_w if self.table_w > 0 else width).height(th).tag("table"))
            var bottom = self.table_y + th
            for k in range(len(self.objects)):
                ref o = self.objects[k]
                var asked = self.asking == k
                var j = self.tables.named(o.source) if o.source != "" else -1
                var card: View
                if j >= 0:
                    card = object_card(o, self.tables.cards[j].sheet, 10 + k, self.version, OBJ_TAP + k, OBJ_CLOSE + k, OBJ_PICK + k)
                else:
                    card = object_card(o, self.frame, 10 + k, self.version, OBJ_TAP + k, OBJ_CLOSE + k, OBJ_PICK + k, WORD + k * 10, k,
                                       self.lit.copy() if asked else List[Int](), self.ask_views() if asked else List[View](), ASK_H if asked else 0)
                items.append(card^.at(o.x, o.y).width(o.w).height(o.h).tag("chart" + String(k) if o.kind == OBJ_CHART else "pivot" + String(k)))
                bottom = max(bottom, o.y + o.h)
            for k in range(len(self.media)):
                ref c = self.media.cards[k]
                items.append(self.media.view(k).at(c.x, c.y).width(c.w).height(c.h).tag(("video" if c.kind == OBJ_VIDEO else "image") + String(k)))
                bottom = max(bottom, c.y + c.h)
            for k in range(len(self.tables)):
                ref t = self.tables.cards[k]
                items.append(self.tables.view(k, self.version).at(t.x, t.y).width(t.w).height(t.h).tag("tablecard" + String(k)))
                bottom = max(bottom, t.y + t.h)
            for k in range(len(self.tracks)):
                ref r = self.tracks.cards[k]
                items.append(self.tracks.view(k, self.version * 100003 + self.track_frame(k)).at(r.x, r.y).width(r.w).height(r.h).tag("track" + String(k)))
                bottom = max(bottom, r.y + r.h)
            for k in range(len(self.docs)):
                ref d = self.docs[k].card
                items.append(self.docs[k].view().at(d.x, d.y).width(d.w).height(d.h).tag("documents" + String(k)))
                bottom = max(bottom, d.y + d.h)
            if ed[2] > 0:
                items.append(self.grid.editor(self.edit_text, CELL_COMMIT, CELL_CANCEL).at(self.table_x + ed[0], self.table_y + HEADER_H + ed[1]).width(ed[2]).height(30))
            var card_roles = List[String]()
            card_roles.append(self.name if self.name != "" else String("table"))
            for k in range(len(self.objects)):
                card_roles.append("chart" + String(k) if self.objects[k].kind == OBJ_CHART else "pivot" + String(k))
            for k in range(len(self.media)):
                card_roles.append(self.media.cards[k].name if self.media.cards[k].name != "" else (String("video") if self.media.cards[k].kind == OBJ_VIDEO else String("image")))
            for k in range(len(self.tables)):
                card_roles.append(self.tables.cards[k].name)
            for _ in range(len(self.tracks)):
                card_roles.append("track")
            for _ in range(len(self.docs)):
                card_roles.append("documents")
            var tones = List[Int]()  # (guided tour spotlight: mojoui.boardlook)
            for i in range(len(items)):
                var base_tone = self.ld.tone(i)
                if base_tone == BOARD_PLAIN and i < len(card_roles):
                    base_tone = self.tour_card_tone(card_roles[i])
                    if base_tone == BOARD_DIM and i == 0 and self.story.focuses(self.starter, "table"):
                        base_tone = BOARD_FOCUS
                tones.append(base_tone)
            var board_w = self.tour_board_width()
            for v in self.ld.views(board_w):
                items.append(v.copy())
            if self.sheet_tab != 0:
                area = self.report_view()
            elif self.free:
                area = FreeCanvas(items^, self.card_rects(), board_w, max(bottom, self.board_h()), self.fb, MOVE, RESIZE, reveal=self.reveal, reveal_count=self.reveal_count,
                                  tones=tones^, on_hold=NO_MSG).fill().grow()
            else:
                area = Board(items^, board_w, max(bottom, self.board_h()), on_move=MOVE, on_resize=RESIZE, reveal=self.reveal, reveal_count=self.reveal_count,
                             tones=tones, on_hold=NO_MSG, clips=True).fill().grow()
        # Sizes come from the window (App.resize), never asked of it, so the window never grows/jitters.
        var show_fx = not focused_tour and self.dest == DEST_DATA and (self.active_table == 0 or self.active_table > len(self.tables))
        var pad = 0 if (not focused_tour and self.dest == DEST_DATA) else (8 if not focused_tour else BOARD_PAD)
        var main = (VStack(fx, area^, spacing=0) if show_fx else VStack(area^, spacing=0)).padding(pad).grow().align(STRETCH)
        if self.sidecar_bottom_active():
            main = VStack(main^, self.sidecar_view(), spacing=0).grow().align(STRETCH)
        var row: View
        if self.inspector_open and not focused_tour and self.dest != DEST_QUERIES:
            row = HStack(main^, self.inspector(), spacing=0).align(STRETCH)
        elif self.sidecar_right_active():
            row = HStack(main^, self.sidecar_view(), spacing=0).align(STRETCH)
        else:
            row = HStack(main^, spacing=0).align(STRETCH)
        var data_tabs = List[Tab]()
        data_tabs.append(Tab(self.sheet_name, "sheet"))
        for k in range(len(self.tables)):
            data_tabs.append(Tab(self.tables.cards[k].name, "table"))
        var active_data_tab = self.active_table if self.active_table < len(data_tabs) else 0
        var chip = List[View]()
        if len(self.marked) > 0:
            chip.append(Button("★ " + String(len(self.marked)) + " marked · Next →", NEXT_MARKED, SUBTLE).tag("next-marked"))
        if self.unread_words() != "":
            chip.append(Button(self.unread_words(), NOT_READ, SUBTLE, icon="triangle-alert").tag("not-read").tooltip("What this holds that isn't in the tables, and why"))
        if self.has_sidecar_content() and self.dest == DEST_DATA:
            var sc_label = "Sidecar: Right" if self.sidecar.dock == DOCK_RIGHT else ("Sidecar: Bottom" if self.sidecar.dock == DOCK_BOTTOM else "Show Sidecar")
            chip.append(Button(sc_label, SIDECAR_TOGGLE, SUBTLE).tag("sidecar-chip"))
        var parts = List[View]()
        if not focused_tour:  # (hide spreadsheet formatting ribbon during the guided tour so robotics story & cards lead)
            parts.append(self.ribbon())
        if focused_tour:
            parts.append(self.story.rail_view(self.starter, self.public, self.frame.rows(), self.view_w, brand="omxplorer"))
        parts.append(row^.fill().grow())
        if not focused_tour and self.dest == DEST_DATA:
            parts.append(BottomTabs(data_tabs, active_data_tab, DATA_TAB, self.renaming, RENAME_SUBMIT, RENAME_CANCEL, chip).height(30))
        if not phone_tour:
            parts.append(self.status().height(30))
        if self.ctx_col >= 0 and self.dest == DEST_DATA and active_data_tab == 0:
            parts.append(self.context_menu())
        if active_data_tab > 0 and self.dest == DEST_DATA and self.row_menu == self.tables.grid_tag(active_data_tab - 1):  # (a table card's row, right-clicked)
            parts.append(ContextMenu(self.row_menu, self.row_menu_x, self.row_menu_y, self.hand_items(), on_close=ROW_MENU_CLOSE))
        parts.append(Clipboard(self.clip_text, self.clip_version))
        for o in self.overlays():
            parts.append(o.copy())
        return VStack(parts^, spacing=0).fill().grow()  # (shell A: the bands join, goal 54)


def groupings_of(sheet: Sheet) -> List[Int]:
    """Text columns by how few values they have (2 or more): a new chart groups by the first (region before customer),
    a new pivot uses the first two."""
    var texts = text_columns(sheet)
    var out = List[Int]()
    var used = List[Bool](length=sheet.stored(), fill=False)
    for _ in range(len(texts)):
        var best = -1
        for c in texts:
            var n = groups_of(sheet, c)
            if not used[c] and n >= 2 and (best < 0 or n < groups_of(sheet, best)):
                best = c
        if best < 0:
            break
        used[best] = True
        out.append(best)
    return out^


def down_and_across(sheet: Sheet, texts: List[Int]) -> Tuple[Int, Int]:
    """A card pivot's first rows and columns from its groupings (fewest values first): the longer of the first two goes
    down the rows, where the card can grow and scroll; its columns are only as many as its width holds."""
    if len(texts) < 2:
        return (texts[0], -1)
    if groups_of(sheet, texts[1]) > groups_of(sheet, texts[0]):
        return (texts[1], texts[0])
    return (texts[0], texts[1])


def column_names(sheet: Sheet, cols: List[Int]) -> List[String]:
    var out = List[String]()
    for c in cols:
        out.append(sheet.name(c))
    return out^


def picks_table(event: Event) -> Bool:
    """A grid event that picks in it (a tap or press on a cell or header, a key, an agent setting its row): not a scroll."""
    return event.number == TAP or event.number == PRESS or event.number == SET_TO or event.number == KEY


def fill_rows(mut rows: CardRows, sheet: Sheet):
    """`rows`' columns read from `sheet` as text (a column the sheet lacks stays empty)."""
    var at = List[Int]()
    for c in rows.columns:
        at.append(sheet.index(c))
    for r in range(sheet.rows()):
        if not sheet.alive(r):
            continue
        var vals = List[String]()
        for i in at:
            vals.append(link_text(sheet, i, r) if i >= 0 else String(""))
        rows.add_row(vals)


def clock_text(t: Float64) -> String:
    """Seconds as m:ss.s ("0:05.3")."""
    var whole = Int(t)
    var tenth = Int((t - Float64(whole)) * 10.0)
    var sec = whole % 60
    return String(whole // 60) + ":" + ("0" if sec < 10 else "") + String(sec) + "." + String(tenth)
