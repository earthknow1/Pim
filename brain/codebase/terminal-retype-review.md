# Terminal Retype review

Test the unchanged clipboard timeout separately from a clipboard that changed but cannot be read.
Include a disabled helper and an unconfirmed write.
Count deletion attempts in each fixture because identical final text can hide an extra Backspace.

Check [ADR 0017](../../docs/adr/0017-automatic-retype-and-app-settings.md) against [RetypeController](../../Sources/TypingAssistant/RetypeController.swift) and the [terminal fixtures](../../docs/verification/typing-reliability.md).
