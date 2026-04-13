# Database Observability

This document defines the minimum observability expected before calling the MartPOS database production-ready.

## Required Signals

### Reliability
- migration failures
- failed deploy workflow runs
- database availability incidents

### Performance
- slow queries
- lock contention / blocked queries
- connection saturation
- high CPU / storage growth

### Business-Critical Errors
- failed sales creation
- failed fiscal draft/submission/validation paths
- failed stock movement writes
- repeated permission-denied RPC failures on critical operator flows

## Minimum Implementation

- One place to inspect database incidents and slow queries
- One alerting path for critical failures
- Ownership documented for triage
- PR/release process requires checking observability after deploy

## Release Check

After any production DB deploy, review:
- migration job result
- smoke test result
- database logs for errors
- slow-query or lock indicators
- fiscal/sales error indicators

## Open Gaps

- Monitoring backend not yet documented in this repo
- Alert thresholds not yet recorded
- Ownership matrix not yet recorded
