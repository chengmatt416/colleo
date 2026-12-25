@echo off
rem Start the bundled Colleo brain on ws://127.0.0.1:8765 (loopback only).
rem Prefers the native Rust colleo.exe binary; falls back to the bundled Python oracle.
if exist "%~dp0brain\colleo.exe" (
  "%~dp0brain\colleo.exe" serve %*
) else (
  "%~dp0brain\python\python.exe" -I -B -m colleo.cli serve %*
)
