# Security scan: java-mysql-app

**Tool:** Trivy · **Scope:** HIGH and CRITICAL · **Date:** 2026-11-25 · **Image:** java-mysql-app:1.7

## Result
41 findings (32 HIGH, 9 CRITICAL) reduced to 2 CRITICAL. OS layer (Ubuntu 26.04): 0.

## What was fixed
- Spring Boot 3.5.5 → 3.5.14 (patch upgrade)
- Version overrides in build.gradle: Tomcat 10.1.59, Spring Framework 6.2.19, Jackson 2.21.7
- Removed unused `logstash-logback-encoder` (it brought in Jackson 3 and 8 findings)

## Accepted risks
| CVE | Affects | Why this app is not exposed |
|---|---|---|
| CVE-2026-47884 | XsltView + "/**" view mapping | No XsltView, no XSLT, no "/**" mapping (grep of src/ returned nothing) |
| CVE-2026-47890 | Server-Sent Events with view fragments | No SSE or view fragments (grep of src/ returned nothing) |

Fixed only in Spring Framework 7.0.9 (Spring Boot 4).

## Review
Re-scan on every build. Remove these acceptances when a fixed 6.2.x release appears (update the override) or after the Spring Boot 4 upgrade.
