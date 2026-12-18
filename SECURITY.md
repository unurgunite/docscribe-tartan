# Security Policy

## Supported versions

| Version | Supported          |
|---------|--------------------|
| 0.2.x   | :white_check_mark: |
| < 0.2   | :x:                |

## Reporting a vulnerability

Report vulnerabilities at
https://github.com/unurgunite/docscribe-tartan/security/advisories/new.

You should receive a response within 72 hours. If you do not, please follow up.

Please do not open public issues for security vulnerabilities.

## Scope

The gem is a client: it sends source text to a local tartan daemon over a UNIX
socket, or runs the `tartan` binary, and writes the types it receives into YARD
comments. Problems in tartan itself, in the Lean toolchain or in docscribe belong
in their own repositories; report them there so the fix lands where the code is.
