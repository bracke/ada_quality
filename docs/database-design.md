# Database design

One Ada-native database owns ten logical tables: projects, assessment runs, indicator results, measurements,
findings, tool executions, assessment events, schema metadata, assessment operations, and operation events.
Every table is registered through an explicit typed row
mapping. External tools run outside write transactions; start, terminal publication, migration, interruption, and
recovery use bounded write transactions. Schema version 7 has explicit migrations from versions 1 through 6, retains
the version-3 run timestamps and lossless payloads, and adds append-only assessment aliases without changing the
catalog shape. Version 5 stores canonical sorted project tags beside each registered path. Version 6 adds a durable
database UUID to schema metadata without changing the table layout.
Version 7 adds the two operation tables transactionally while preserving the database UUID and historical evidence.
Registered-source preparation atomically binds one immutable caller request to one allocated run; execution and
fenced publication remain separately gated.
