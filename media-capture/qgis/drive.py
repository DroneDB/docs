"""Adds the orthophoto of $DOCS_QGIS_URL to QGIS the way a user does, for record.sh.

Runs inside QGIS (qgis --code). Each step finds its widget, moves the X pointer to it and clicks with
xdotool, so the screen shows a real pointer on real controls. Writes a file in $DOCS_QGIS_OUT for each moment
that record.sh needs: ready, dialog (the URL is in the field, Add not clicked yet; its text is the place of the
window on the screen), add and loaded (their text is the time: record.sh cuts the wait between them), done.
With $DOCS_QGIS_DIALOG_ONLY it stops at dialog.
"""
import os
import subprocess
import time
import traceback

from qgis.core import QgsProject
from qgis.gui import QgsFileWidget
from qgis.PyQt.QtCore import QPoint, Qt, QTimer
from qgis.PyQt.QtGui import QCursor
from qgis.PyQt.QtWidgets import QApplication, QComboBox, QDialog, QLineEdit, QMenu, QPushButton, QRadioButton
from qgis.utils import iface

URL = os.environ['DOCS_QGIS_URL']
OUT = os.environ['DOCS_QGIS_OUT']
DIALOG_ONLY = bool(os.environ.get('DOCS_QGIS_DIALOG_ONLY'))
MOVE_STEPS, MOVE_MS = 30, 18
RETRY_MS, RETRIES = 300, 250        # the raster is read from the network: up to 75 s


def mark(name, text=''):
    with open(os.path.join(OUT, name), 'w') as f:
        f.write(text + '\n')


def key(*args):
    subprocess.Popen(['xdotool', *args])


def visible(kind, accept=lambda w: True):
    """The visible widget of a class that accept() takes; IndexError tells the step that it is not there yet."""
    return [w for w in QApplication.allWidgets() if isinstance(w, kind) and w.isVisible() and accept(w)][0]


def middle(widget):
    return widget.mapToGlobal(widget.rect().center())


def dialog():
    return visible(QDialog, lambda w: 'Data Source Manager' in w.windowTitle())


def in_dialog(kind, accept=lambda w: True):
    box = dialog()
    return visible(kind, lambda w: box.isAncestorOf(w) and accept(w))


def label(item):
    """The text of a button or an action without the mark of its mnemonic (&)."""
    return item.text().replace('&', '')


def menu_item(menu, text):
    action = [a for a in menu.actions() if label(a).startswith(text)][0]
    return menu.mapToGlobal(menu.actionGeometry(action).center())


def open_menu(text):
    return visible(QMenu, lambda m: any(label(a).startswith(text) for a in m.actions()))


def layer_menu():
    bar = iface.mainWindow().menuBar()
    action = [a for a in bar.actions() if label(a) == 'Layer'][0]
    return bar.mapToGlobal(bar.actionGeometry(action).center())


def radio():
    button = in_dialog(QRadioButton, lambda w: label(w).startswith('Protocol'))
    return button.mapToGlobal(QPoint(10, button.height() // 2))


def protocol_type():
    return in_dialog(QComboBox, lambda w: w.findText('HTTP', Qt.MatchStartsWith) >= 0)


def http_item():
    combo = protocol_type()
    view = combo.view()
    if not view.isVisible():
        raise IndexError('the list of the types is not open yet')
    index = combo.model().index(combo.findText('HTTP', Qt.MatchStartsWith), 0)
    return view.viewport().mapToGlobal(view.visualRect(index).center())


def uri_field():
    return in_dialog(QLineEdit, lambda w: isinstance(w.parentWidget(), QgsFileWidget) or 'URI' in w.objectName())


def paste():
    QApplication.clipboard().setText(URL)
    key('key', 'ctrl+v')


def url_is_in():
    if URL not in uri_field().text():
        raise IndexError('the URL is not in the field yet')
    uri_field().home(False)              # the start of the URL says more than its end
    box = dialog().frameGeometry()
    scale = dialog().devicePixelRatioF()
    mark('dialog', ' '.join(str(round(v * scale)) for v in (box.x(), box.y(), box.width(), box.height())))


def layer_is_in():
    if not QgsProject.instance().mapLayers() or iface.mapCanvas().isDrawing():
        raise IndexError('the layer is not drawn yet')


# (what to do, pause after it in ms, file that gets the time of the click). A function that returns a point is a
# click on it. The time of the click on Add is taken before it: QGIS runs no timer while it opens the raster.
STEPS = [
    (lambda: mark('ready'), 1500),
    (layer_menu, 600),
    (lambda: menu_item(open_menu('Add Layer'), 'Add Layer'), 600),
    (lambda: menu_item(open_menu('Add Raster Layer'), 'Add Raster Layer'), 1500),
    (radio, 900),
    (lambda: middle(protocol_type()), 600),
    (http_item, 700),
    (lambda: middle(uri_field()), 500),
    (paste, 1200),
    (url_is_in, 2500),
    (lambda: middle(in_dialog(QPushButton, lambda w: label(w) == 'Add')), 1500, 'add'),
    (layer_is_in, 0),
    (lambda: mark('loaded', str(time.time())), 1500),
    (lambda: middle(in_dialog(QPushButton, lambda w: label(w) == 'Close')), 1000),
    (layer_is_in, 2500),
    (lambda: mark('done'), 0),
]


def move_and_click(point, then, time_file):
    start = QCursor.pos()

    def step(i=1):
        t = i / MOVE_STEPS
        t = t * t * (3 - 2 * t)
        QCursor.setPos(QPoint(round(start.x() + (point.x() - start.x()) * t), round(start.y() + (point.y() - start.y()) * t)))
        if i < MOVE_STEPS:
            QTimer.singleShot(MOVE_MS, lambda: step(i + 1))
        else:
            QTimer.singleShot(200, click)

    def click():
        if time_file:
            mark(time_file, str(time.time()))
        # Qt opens a menu only after a motion event of the X server, which QCursor.setPos does not send
        key('mousemove_relative', '1', '1', 'sleep', '0.1', 'mousedown', '1', 'sleep', '0.1', 'mouseup', '1')
        then()

    step()


def run(i=0, tries=0):
    if i == len(STEPS) or (DIALOG_ONLY and os.path.exists(os.path.join(OUT, 'dialog'))):
        return
    action, pause, *time_file = STEPS[i]
    try:
        point = action()
    except IndexError as e:   # not there yet: the widget opens, or the raster is read from the network
        if tries < RETRIES:
            QTimer.singleShot(RETRY_MS, lambda: run(i, tries + 1))
        else:
            mark('failed', f'step {i}: {e}')
        return
    except Exception:
        mark('failed', f'step {i}: {traceback.format_exc()}')
        return
    after = lambda: QTimer.singleShot(pause, lambda: run(i + 1))
    if isinstance(point, QPoint):
        move_and_click(point, after, time_file[0] if time_file else None)
    else:
        after()


def start():
    window = iface.mainWindow()
    window.showMaximized()
    iface.newProject()                      # an empty map instead of the welcome page
    bar = iface.messageBar()                # its notices ("Installed font ...") are not part of the steps
    bar.widgetAdded.connect(lambda item: QTimer.singleShot(0, bar.clearWidgets))
    bar.clearWidgets()
    QTimer.singleShot(3500, run)


QTimer.singleShot(4000, start)
