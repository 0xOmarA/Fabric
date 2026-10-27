# FabricDesignTests fixtures

Data the design target's tests read by path, excluded from the target's sources in `Package.swift`: W14.1's
`ReferenceMeasurements.json` (DESIGN.md 2.12) lives here. Nothing in this folder is an owner capture: captures stay
in `.build/design-refs/owner/` of the main checkout and are never copied into the repository (DESIGN.md 5.6).
