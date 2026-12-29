# 0.1.2

* Support Dio 5.9 through the current 5.x series. Queries capture retry statuses at declaration.
* Check every invalidation target before merging duplicates. A final 2xx other than 202 invalidates named queries even if decoding the response fails. The caller still receives the decode failure.
* Recover from type mismatches in old disk snapshots by fetching current data.
* Track idle bytes incrementally and reuse the body size on HTTP 304 responses.

# 0.1.1

* Added a feature banner and Android profile results to the README. No runtime changes.

# 0.1.0

* Added lazy typed REST queries, a Flutter `DataView`, listenable selectors and a repository adapter.
* Shared equivalent reads across subscribers. Cancelled abandoned requests and rejected superseded results.
* Added GET deadlines, bounded retries, credential renewal, ETag validation and opt-in offline snapshots.
* Added independent form commands, field validation, pending and unconfirmed write outcomes, and targeted invalidation.
* Added acknowledged boolean settings and a separate storage package.
* Included an offline projects demo, API documentation and reproducible comparisons.
