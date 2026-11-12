# Backbone

### 10.6 Change records

| Id | Wave | Change | Reason |
|----|------|--------|--------|
| CR-W13-17 | W13.1 | `Clock.read` returns the instant (CR-W13-173 cites it). | A first record. |
| CR-W13-173 | W13.2 | `FencedWriter.write` takes a flush. | Taken by one branch. |
| CR-W13-172 | W13.3 | No frozen API changed. | Another record. |

## 11. Backbone acceptance tests

| Id | Test |
|----|------|
| BB-A23 | `tenSendsShowTheirEchoes` (CR-W13-173) |

## Appendix. Superseded facts

| Id | What it recorded | Replaced by |
|----|------------------|-------------|
| F17 | A fact. | F23 |
| CR-W13-173 | W12.7g | A merge gate's proxy. | Taken by another branch the same day; the union merge kept both rows. |
|  CR-W13-173  | W12.7r | Its third use. | A row with padded cells is the same id. |
