#!/bin/sh
# app-misc/claude-desktop[hardened]: Claude Desktop runs only in its sandbox.
# The program file is mounted at this path only inside the sandbox. Here the
# path leads to the hardened launcher, so start-at-login entries and other
# links the app wrote while it ran unconfined start it in the sandbox.
exec /usr/bin/claude-desktop "$@"
