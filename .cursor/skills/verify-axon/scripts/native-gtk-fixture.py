#!/usr/bin/env python3
"""Minimal headless GTK3 fixture app for axon AT-SPI2 native desktop verification.

Run under GDK_BACKEND=broadway with GTK_A11Y=atspi and NO_AT_BRIDGE=0 against an
isolated D-Bus session bus + at-spi2-registryd.
"""

import signal
import sys

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk  # noqa: E402


class NativeVerificationWindow(Gtk.Window):
    def __init__(self) -> None:
        super().__init__(title="Axon Native Verification Fixture")
        self.set_default_size(480, 260)
        self.connect("destroy", Gtk.main_quit)

        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        box.set_margin_top(12)
        box.set_margin_bottom(12)
        box.set_margin_start(12)
        box.set_margin_end(12)
        self.add(box)

        self.entry = Gtk.Entry()
        self.entry.set_placeholder_text("Enter note")
        self.entry.get_accessible().set_name("Note Input")
        box.pack_start(self.entry, False, False, 0)

        self.apply_btn = Gtk.Button(label="Apply Note")
        self.apply_btn.connect("clicked", self._on_apply)
        box.pack_start(self.apply_btn, False, False, 0)

        self.remove_btn = Gtk.Button(label="Remove Action")
        self.remove_btn.connect("clicked", self._on_remove_action)
        box.pack_start(self.remove_btn, False, False, 0)

        self.status_label = Gtk.Label(label="Status: ready")
        self.status_label.set_xalign(0.0)
        box.pack_start(self.status_label, False, False, 0)

        self.box = box

    def _on_apply(self, _btn: Gtk.Button) -> None:
        text = self.entry.get_text().strip()
        if not text:
            text = "(empty)"
        self.status_label.set_text(f"Applied: {text}")

    def _on_remove_action(self, _btn: Gtk.Button) -> None:
        if self.apply_btn is not None:
            self.box.remove(self.apply_btn)
            self.apply_btn.destroy()
            self.apply_btn = None
        self.status_label.set_text("Status: action removed")


def main() -> int:
    win = NativeVerificationWindow()
    win.show_all()

    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, Gtk.main_quit)
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, Gtk.main_quit)

    Gtk.main()
    return 0


if __name__ == "__main__":
    sys.exit(main())
