"""Headless bridge used by the native iOS app (contrib/ios).

The SwiftUI front end embeds CPython, starts this module, and talks to the
regular Electrum daemon over a loopback-only, password-protected JSON-RPC
socket. No Electrum core code is modified.
"""
