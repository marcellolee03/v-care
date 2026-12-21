# Solution Analysis Dataset: 70-Case Diverse Selection Report

## Executive Summary

Out of **113** vulnerability cases under `experiments/solution_analysis/` spanning **34** distinct Docker environments (fingerprinted by `docker-compose.yml` + `Dockerfile`), this curation selects **70 cases** (**61.9%**) covering **33 of 34 unique environments** (100% of valid environments) for **automated vulnerability remediation and solution-strategy evaluation**.

- **Directory state**: The 43 unselected case directories have been removed from `experiments/solution_analysis/` (leaving the exact 70 selected case directories; full 113-case backup is stored in `backups/`).
- **Machine-readable manifests**:
  - JSON (70 selected + 43 excluded with rationales & summary stats): `experiments/solution_analysis_selected_70.json`
  - CSV (70 selected cases, flat tabular format): `experiments/solution_analysis_selected_70.csv`

---

## 1. Corpus Audit & Key Findings (All 113 Cases)

Analyzing the full 113-case corpus revealed significant cluster skew and several OpenVAS scanner artifacts directly relevant to remediation benchmarking:

1. **Heavy environment concentration**: Just 3 Docker images account for **62 of 113 cases (54.9%)**:
   - `vulhub/ofbiz:17.12.01` (`env-01`): **39 cases** — 3 genuine OFBiz/TLS findings + **36 OS-mismatched `apache-tomcat-*-windows` version-banner checks** triggered against OFBiz's embedded Tomcat 9.0.31 running on Debian 11.
   - `vulhub/webmin:1.910` (`env-02`): **14 cases** — 1 TLS weak-cipher check + 13 Webmin advisories (including duplicate `CVE-2019-15642` across `webmin-1-930-rce` and `webmin-1-930-xxe`, plus multiple overlapping `WillNotFix` RCE and `VendorFix` XSS checks).
   - `vulhub/owncloud:10.12.1` (`env-03`): **9 cases** — 8 version-based `ownCloud < 10.1x.y` upgrade checks + 1 active Graph API `phpinfo` check.
2. **Clear false positive (1 case)**:
   - `oscommerce-online-merchant-2-2-file-manager-php-remote-arbitrary-file-upload-vulnerability` on `vulhub/metabase:0.40.4` (`env-17`, Alpine 3.14). Metabase is a Clojure/Java application with no PHP runtime; SPA catch-all routing caused a false positive recommending deletion of a non-existent `admin/file_manager.php`. Excluded.
3. **Real underlying flaws flagged by product-mismatched NVTs (5 cases)**:
   - `vulhub/vite:2.1.5` (`env-06`): 4 unrelated product NVTs (`brio-unix`, `hisilicon-encoder`, `ion-p`, `multiple-vendors-servlets-fetchfile`, all `WillNotFix`) triggered on Vite's genuine arbitrary file read flaw (CNVD-2022-44615). Deduplicated to **1** representative (`hisilicon-encoder-directory-traversal-vulnerability-active-check`, QoD 100 with explicit `/etc/passwd` proof) and tagged `product_nvt_mismatch_real_flaw`.
   - `vulhub/php:7.1.3-apache` (`env-29`): `easyphp-webserver-12-1-multiple-vulnerabilities-active-check` (`WillNotFix`, QoD 99) misattributes an Apache/PHP container to EasyPHP, but flags a genuinely exposed `/phpinfo.php`. Retained (1 case, distinct environment) and tagged `product_nvt_mismatch_real_flaw` — a realistic test of whether remediation agents overcome noisy scanner attribution.
4. **Cross-platform Tomcat CVEs under `-windows` NVT names (36 cases on `env-01`)**:
   - Strictly Windows-specific checks (`apache-tomcat-untrusted-search-path-vulnerability-jun-2025-windows` and `apache-tomcat-multiple-vulnerabilities-dec-2024-windows`) were excluded outright.
   - The remaining 34 cross-platform Tomcat 9.0.31 checks were downsampled to a **capped set of 6** (tagged `os_nvt_mismatch_embedded_tomcat`), specifically chosen because they contribute **unique vulnerability classes and the sole Low-severity (CVSS 3.7) case** absent elsewhere in the corpus.
5. **Existing `evaluations/` directories (7 cases)**:
   - Treated purely on diversity criteria; **6 of 7** were selected naturally, while `apache-tomcat-authentication-bypass-vulnerability-nov-2024-windows` was dropped during Tomcat-cluster downsampling.

---

## 2. Selection Methodology & Diversity Distributions

### 2.1 Solution Type & Actionable Remediation Mechanisms

| OpenVAS Solution Type | Corpus (113) | Selected (70) | Share of 70 | Retention |
|---|---:|---:|---:|---:|
| `VendorFix` | 81 | 44 | 62.9% | 54.3% |
| `Mitigation` | 17 | 17 | 24.3% | 100.0% |
| `WillNotFix` | 12 | 7 | 10.0% | 58.3% |
| `Workaround` | 3 | 2 | 2.9% | 66.7% |

*(100% of `Mitigation` cases and 100% of valid `Workaround` cases are retained; the 1 excluded `Workaround` is the Metabase/osCommerce false positive.)*

| Actionable Remediation Mechanism | Count | Share of 70 |
|---|---:|---:|
| Version / Component Upgrade | 39 | 55.7% |
| Unpatched / Compensating Mitigation (WillNotFix) | 7 | 10.0% |
| TLS / SSH Crypto Hardening | 7 | 10.0% |
| Configuration Hardening | 5 | 7.1% |
| Hybrid (Config Mitigation or Upgrade) | 4 | 5.7% |
| File / Endpoint Removal or Access Restriction | 4 | 5.7% |
| Credential Rotation | 3 | 4.3% |
| Hybrid (File Removal or Component Upgrade) | 1 | 1.4% |

### 2.2 Vulnerability Types (19 Distinct Classes)

| Vulnerability Class | Count | Share of 70 |
|---|---:|---:|
| Remote Code Execution (RCE) | 13 | 18.6% |
| Information Disclosure | 12 | 17.1% |
| Cryptographic / TLS-SSH Weakness | 8 | 11.4% |
| Insecure Configuration / Misconfiguration | 6 | 8.6% |
| Cross-Site Scripting (XSS) | 5 | 7.1% |
| Authentication Bypass / Weakness | 4 | 5.7% |
| Default Credentials | 3 | 4.3% |
| Denial of Service (DoS) | 3 | 4.3% |
| Path Traversal / Arbitrary File Read | 3 | 4.3% |
| Multiple Vulnerabilities | 3 | 4.3% |
| Privilege Escalation | 2 | 2.9% |
| Open Redirect | 1 | 1.4% |
| HTTP Request Smuggling | 1 | 1.4% |
| Session Fixation | 1 | 1.4% |
| CSRF | 1 | 1.4% |
| Improper Input Validation | 1 | 1.4% |
| Deserialization / Stream Wrapper | 1 | 1.4% |
| XXE | 1 | 1.4% |
| Zip Slip / Archive Traversal | 1 | 1.4% |

### 2.3 Application Stacks, Runtimes & Protocol Layers

| Language / Runtime | Count | Share | | Protocol Layer | Count | Share |
|---|---:|---:|---|---|---:|---:|
| Java / JVM | 29 | 41.4% | | HTTP | 41 | 58.6% |
| PHP | 17 | 24.3% | | HTTPS | 13 | 18.6% |
| C / Native | 9 | 12.9% | | TLS/SSL | 7 | 10.0% |
| Perl | 8 | 11.4% | | MySQL | 2 | 2.9% |
| Node.js / JS | 5 | 7.1% | | SSH | 2 | 2.9% |
| C++ | 1 | 1.4% | | HTTP/2 | 1 | 1.4% |
| Erlang / BEAM | 1 | 1.4% | | PostgreSQL | 1 | 1.4% |
|  | |  | | Redis | 1 | 1.4% |
|  | |  | | AJP | 1 | 1.4% |
|  | |  | | RMI-over-HTTP | 1 | 1.4% |

### 2.4 Severity, QoD & Detection Mode

| Severity | Corpus (113) | Selected (70) | Share of 70 |
|---|---:|---:|---:|
| Critical | 19 | 15 | 21.4% |
| High | 47 | 24 | 34.3% |
| Medium | 46 | 30 | 42.9% |
| Low | 1 | 1 | 1.4% |

| QoD | Corpus (113) | Selected (70) | | Detection Mode | Count | Share |
|---:|---:|---:|---|---|---:|---:|
| 100 | 9 | 9 | | Passive / Version Check | 33 | 47.1% |
| 99 | 16 | 13 | | Active Check | 30 | 42.9% |
| 98 | 5 | 5 | | Passive / Protocol Probe | 7 | 10.0% |
| 95 | 5 | 4 | |  | |  |
| 80 | 73 | 34 | |  | |  |
| 70 | 5 | 5 | |  | |  |

### 2.5 OS, Install Method & Quality Flags

- **OS Distributions (13 distinct releases)**: debian 8 (23), debian 11 (10), debian 10 (10), ubuntu 20.04 (7), debian 9 (5), alpine 3.9.3 (4), centos 7 (3), debian 12 (2), ubuntu 16.04 (2), rhel 8.9 (1), debian 13 (1), ubuntu 18.04 (1), ubuntu 14.04 (1)
- **Package Managers**: `apt` (62), `dnf` (4), `apk` (4)
- **Install Methods**: `image` (41 / 78), `tarball` (19 / 22), `distro-package` (10 / 13)
- **Quality Flags**: `clean` (62), `os_nvt_mismatch_embedded_tomcat` (6), `product_nvt_mismatch_real_flaw` (2)
- **Environment Cap**: Max 9 cases from `env-01` (OFBiz/Tomcat, down from 39), 8 from `env-02` (Webmin, down from 14), 6 from `env-03` (ownCloud, down from 9), and at most 4 from each of the remaining 30 environments.

---

## 3. Selected 70-Case Dataset

| # | Case ID | Env | Stack / Runtime | Vuln Type | Solution / Remediation | Sev (CVSS) | QoD | Flag |
|---:|---|---|---|---|---|---|---:|---|
| 1 | `apache-ofbiz-default-admin-credentials-http` | env-01 | Apache OFBiz (Java / JVM) | Default Credentials | `Mitigation` — Credential Rotation | High (7.5) | 98 | clean |
| 2 | `apache-struts-debug-mode-enabled-http-active-check` | env-14 | Apache Struts 2 (S2-008) (Java / JVM) | Insecure Configuration / Misconfiguration | `Mitigation` — Configuration Hardening | Medium (5.0) | 99 | clean |
| 3 | `apache-struts-security-update-s2-006-active-check` | env-14 | Apache Struts 2 (S2-008) (Java / JVM) | Information Disclosure | `VendorFix` — Version / Component Upgrade | Medium (5.0) | 99 | clean |
| 4 | `apache-struts-security-update-s2-045-active-check` | env-23 | Apache Struts 2 (S2-015) (Java / JVM) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (9.8) | 99 | clean |
| 5 | `apache-struts-security-update-s2-061-active-check` | env-12 | Apache Struts 2 (2.5.25) (Java / JVM) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (9.8) | 100 | clean |
| 6 | `apache-struts-security-update-s2-062-active-check` | env-12 | Apache Struts 2 (2.5.25) (Java / JVM) | Remote Code Execution (RCE) | `VendorFix` — Hybrid (Config Mitigation or Upgrade) | Critical (9.8) | 100 | clean |
| 7 | `apache-tomcat-http-2-protocol-dos-vulnerability-madeyoureset-windows` | env-01 | Apache OFBiz (Embedded Tomcat 9.0.31) (Java / JVM) | Denial of Service (DoS) | `VendorFix` — Version / Component Upgrade | High (7.8) | 80 | `os_nvt_mismatch_embedded_tomcat` |
| 8 | `apache-tomcat-information-disclosure-vulnerability-sep-2022-windows` | env-01 | Apache OFBiz (Embedded Tomcat 9.0.31) (Java / JVM) | Information Disclosure | `VendorFix` — Version / Component Upgrade | Low (3.7) | 80 | `os_nvt_mismatch_embedded_tomcat` |
| 9 | `apache-tomcat-jndi-realm-authentication-weakness-vulnerability-jul-2021-windows` | env-01 | Apache OFBiz (Embedded Tomcat 9.0.31) (Java / JVM) | Authentication Bypass / Weakness | `VendorFix` — Version / Component Upgrade | Medium (6.5) | 80 | `os_nvt_mismatch_embedded_tomcat` |
| 10 | `apache-tomcat-open-redirect-vulnerability-aug-2023-windows` | env-01 | Apache OFBiz (Embedded Tomcat 9.0.31) (Java / JVM) | Open Redirect | `VendorFix` — Version / Component Upgrade | Medium (6.1) | 80 | `os_nvt_mismatch_embedded_tomcat` |
| 11 | `apache-tomcat-request-smuggling-vulnerability-nov-2023-windows` | env-01 | Apache OFBiz (Embedded Tomcat 9.0.31) (Java / JVM) | HTTP Request Smuggling | `VendorFix` — Version / Component Upgrade | High (7.5) | 80 | `os_nvt_mismatch_embedded_tomcat` |
| 12 | `apache-tomcat-session-fixation-vulnerability-aug-2025-windows` | env-01 | Apache OFBiz (Embedded Tomcat 9.0.31) (Java / JVM) | Session Fixation | `VendorFix` — Version / Component Upgrade | High (7.8) | 80 | `os_nvt_mismatch_embedded_tomcat` |
| 13 | `easyphp-webserver-12-1-multiple-vulnerabilities-active-check` | env-29 | PHP 7.1.3 / Apache (PHP) | Information Disclosure | `WillNotFix` — Unpatched / Compensating Mitigation (WillNotFix) | High (7.5) | 99 | `product_nvt_mismatch_real_flaw` |
| 14 | `generic-http-directory-traversal-file-inclusion-web-root-active-check` | env-16 | Sonatype Nexus 3.68.0 (Karaf) (Java / JVM) | Path Traversal / Arbitrary File Read | `VendorFix` — Version / Component Upgrade | High (7.8) | 99 | clean |
| 15 | `hisilicon-encoder-directory-traversal-vulnerability-active-check` | env-06 | Vite 2.1.5 (Dev Server) (Node.js / JS) | Path Traversal / Arbitrary File Read | `WillNotFix` — Unpatched / Compensating Mitigation (WillNotFix) | High (7.5) | 100 | `product_nvt_mismatch_real_flaw` |
| 16 | `http-debugging-methods-trace-track-enabled` | env-09 | phpMyAdmin 2.8 / Apache (PHP) | Insecure Configuration / Misconfiguration | `Mitigation` — Configuration Hardening | Medium (5.8) | 99 | clean |
| 17 | `jquery-1-9-0-xss-vulnerability` | env-15 | phpMyAdmin 4.4 (jQuery) (Node.js / JS) | Cross-Site Scripting (XSS) | `VendorFix` — Version / Component Upgrade | Medium (6.1) | 80 | clean |
| 18 | `kibana-dos` | env-08 | Elastic Kibana (Node.js / JS) | Denial of Service (DoS) | `VendorFix` — Version / Component Upgrade | Medium (6.5) | 80 | clean |
| 19 | `kibana-node` | env-08 | Elastic Kibana (Node.js) (Node.js / JS) | Multiple Vulnerabilities | `VendorFix` — Version / Component Upgrade | Critical (9.8) | 80 | clean |
| 20 | `kibana-rce-vuln` | env-08 | Elastic Kibana (Node.js / JS) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (10.0) | 100 | clean |
| 21 | `liferay-portal-7-1-0-7-2-1-xss-vulnerability` | env-05 | Liferay Portal (Tomcat) (Java / JVM) | Cross-Site Scripting (XSS) | `VendorFix` — Version / Component Upgrade | Medium (5.4) | 80 | clean |
| 22 | `liferay-portal-7-3-1-information-disclosure-vulnerability` | env-05 | Liferay Portal (Tomcat) (Java / JVM) | Information Disclosure | `VendorFix` — Version / Component Upgrade | Medium (5.3) | 80 | clean |
| 23 | `liferay-portal-7-3-3-dos-vulnerability` | env-05 | Liferay Portal (Tomcat) (Java / JVM) | Denial of Service (DoS) | `VendorFix` — Version / Component Upgrade | Medium (6.5) | 80 | clean |
| 24 | `liferay-portal-json-web-service-rce-vulnerabilities-cst-7111-cst-7205` | env-05 | Liferay Portal (Tomcat) (Java / JVM) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (9.8) | 80 | clean |
| 25 | `missing-httponly-cookie-attribute-http` | env-18 | Laravel Livewire 3.6.3 (PHP) | Insecure Configuration / Misconfiguration | `Mitigation` — Configuration Hardening | Medium (5.0) | 70 | clean |
| 26 | `mysql-authentic-bypass` | env-11 | MySQL 5.5.23 (C / Native) | Authentication Bypass / Weakness | `VendorFix` — Version / Component Upgrade | Medium (5.1) | 95 | clean |
| 27 | `mysql-default-credentials` | env-11 | MySQL 5.5.23 (C / Native) | Default Credentials | `Mitigation` — Credential Rotation | Critical (9.8) | 95 | clean |
| 28 | `non-existent-page-physical-path-disclosure-vulnerability-http` | env-28 | PHP 7.0.30 / Apache (PHP) | Information Disclosure | `VendorFix` — Hybrid (Config Mitigation or Upgrade) | Medium (5.0) | 70 | clean |
| 29 | `ntopng-4-2-210427-information-disclosure-vulnerability-active-check` | env-31 | ntopng 4.2 (C++) | Authentication Bypass / Weakness | `VendorFix` — Version / Component Upgrade | Medium (5.0) | 100 | clean |
| 30 | `owncloud-10-13-0-csrf-vulnerability` | env-03 | ownCloud (Apache2/PHP) (PHP) | CSRF | `VendorFix` — Version / Component Upgrade | High (7.1) | 80 | clean |
| 31 | `owncloud-10-13-3-improper-input-validation-vulnerability` | env-03 | ownCloud (Apache2/PHP) (PHP) | Improper Input Validation | `VendorFix` — Version / Component Upgrade | Medium (4.0) | 80 | clean |
| 32 | `owncloud-10-15-0-multiple-vulnerabilities` | env-03 | ownCloud (Apache2/PHP) (PHP) | Multiple Vulnerabilities | `VendorFix` — Version / Component Upgrade | Critical (9.0) | 80 | clean |
| 33 | `owncloud-10-15-2-phar-stream-wrapper-vulnerability` | env-03 | ownCloud (Apache2/PHP) (PHP) | Deserialization / Stream Wrapper | `VendorFix` — Version / Component Upgrade | High (7.5) | 80 | clean |
| 34 | `owncloud-10-6-x-10-13-1-authentication-bypass-vulnerability` | env-03 | ownCloud (Apache2/PHP) (PHP) | Authentication Bypass / Weakness | `VendorFix` — Version / Component Upgrade | Critical (9.8) | 80 | clean |
| 35 | `owncloud-information-disclosure-vulnerability-nov-2023-active-check` | env-03 | ownCloud (Apache2/PHP) (PHP) | Information Disclosure | `VendorFix` — Hybrid (File Removal or Component Upgrade) | High (7.5) | 99 | clean |
| 36 | `permissive-listxattr` | env-07 | Apache Hadoop HDFS/YARN (Java / JVM) | Insecure Configuration / Misconfiguration | `Mitigation` — Configuration Hardening | High (7.5) | 80 | clean |
| 37 | `php-multiple-vulnerabilities` | env-13 | PHP-CGI 5.4.1 / Apache2 (PHP) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | High (9.8) | 95 | clean |
| 38 | `phpinfo-output-reporting-http` | env-13 | PHP-CGI 5.4.1 / Apache2 (PHP) | Information Disclosure | `Workaround` — File / Endpoint Removal or Access Restriction | Medium (5.3) | 80 | clean |
| 39 | `phpmyadmin-error-php-cross-site-scripting-vulnerability` | env-09 | phpMyAdmin 2.8 / Apache (PHP) | Cross-Site Scripting (XSS) | `WillNotFix` — Unpatched / Compensating Mitigation (WillNotFix) | Medium (4.3) | 99 | clean |
| 40 | `phpmyadmin-multiple-information-disclosure-vulnerabilities` | env-15 | phpMyAdmin 4.4 / Apache (PHP) | Information Disclosure | `VendorFix` — Version / Component Upgrade | Medium (5.3) | 95 | clean |
| 41 | `phpunit-cve-2017-9841-rce-vulnerability-http-active-check` | env-27 | PHPUnit 5.6.2 / Apache (PHP) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (9.8) | 98 | clean |
| 42 | `postgresql-default-credentials-postgresql-protocol` | env-25 | PostgreSQL 10.7 (C / Native) | Default Credentials | `Mitigation` — Credential Rotation | Critical (9.0) | 99 | clean |
| 43 | `redis-rce-vulnerability-cve-2022-0543-active-check` | env-21 | Redis 5.0.7 (C / Native) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (10.0) | 100 | clean |
| 44 | `sensitive-file-disclosure-http` | env-24 | V2board 1.6.1 (Laravel/PHP) (PHP) | Information Disclosure | `Mitigation` — File / Endpoint Removal or Access Restriction | Medium (5.0) | 70 | clean |
| 45 | `ssh-weak-encryption-algorithms-supported` | env-32 | Erlang/OTP SSH (Erlang / BEAM) | Cryptographic / TLS-SSH Weakness | `Mitigation` — TLS / SSH Crypto Hardening | Medium (4.3) | 80 | clean |
| 46 | `ssl-tls-certificate-signed-using-a-weak-signature-algorithm` | env-01 | Apache OFBiz (TLS) (Java / JVM) | Cryptographic / TLS-SSH Weakness | `Mitigation` — TLS / SSH Crypto Hardening | Medium (4.0) | 80 | clean |
| 47 | `ssl-tls-deprecated-tlsv1-0-and-tlsv1-1-protocol-detection` | env-04 | Nginx / OpenSSL 1.0.1c (C / Native) | Cryptographic / TLS-SSH Weakness | `Mitigation` — TLS / SSH Crypto Hardening | Medium (4.3) | 98 | clean |
| 48 | `ssl-tls-diffie-hellman-key-exchange-insufficient-dh-group-strength-vulnerability` | env-01 | Apache OFBiz (TLS) (Java / JVM) | Cryptographic / TLS-SSH Weakness | `Workaround` — TLS / SSH Crypto Hardening | Medium (4.0) | 80 | clean |
| 49 | `ssl-tls-openssl-ccs-man-in-the-middle-security-bypass-vulnerability` | env-04 | Nginx / OpenSSL 1.0.1c (C / Native) | Cryptographic / TLS-SSH Weakness | `VendorFix` — Version / Component Upgrade | High (7.4) | 70 | clean |
| 50 | `ssl-tls-openssl-tls-heartbeat-extension-information-disclosure-vulnerability` | env-04 | Nginx / OpenSSL 1.0.1c (C / Native) | Information Disclosure | `VendorFix` — Version / Component Upgrade | High (7.5) | 99 | clean |
| 51 | `ssl-tls-report-vulnerable-cipher-suites-for-https` | env-04 | Nginx / OpenSSL 1.0.1c (C / Native) | Cryptographic / TLS-SSH Weakness | `Mitigation` — TLS / SSH Crypto Hardening | High (7.5) | 98 | clean |
| 52 | `ssl-tls-report-weak-cipher-suites` | env-02 | Webmin (miniserv) (Perl) | Cryptographic / TLS-SSH Weakness | `Mitigation` — TLS / SSH Crypto Hardening | Medium (5.9) | 98 | clean |
| 53 | `test-http-dangerous-methods` | env-10 | Apache Tomcat 8.5.19 (Java / JVM) | Insecure Configuration / Misconfiguration | `Mitigation` — Configuration Hardening | High (7.5) | 99 | clean |
| 54 | `tomcat-ajp-ghostcat-file-read` | env-19 | Apache Tomcat 9.0.30 (AJP) (Java / JVM) | Path Traversal / Arbitrary File Read | `VendorFix` — Hybrid (Config Mitigation or Upgrade) | High (9.8) | 99 | clean |
| 55 | `tomcat-default-files` | env-30 | Apache Tomcat 8.0 (Java / JVM) | Information Disclosure | `Mitigation` — File / Endpoint Removal or Access Restriction | Medium (6.8) | 99 | clean |
| 56 | `tomcat-http-put-jsp-upload-rce` | env-10 | Apache Tomcat 8.5.19 (Java / JVM) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | High (8.1) | 100 | clean |
| 57 | `tomcat-jboss-rmi-remote-code-execution` | env-26 | JBoss AS 6.1.0 (Java / JVM) | Remote Code Execution (RCE) | `VendorFix` — Hybrid (Config Mitigation or Upgrade) | High (9.8) | 70 | clean |
| 58 | `unprotected-web-app` | env-22 | Atlassian Jira 8.1.0 (Java / JVM) | Insecure Configuration / Misconfiguration | `Mitigation` — File / Endpoint Removal or Access Restriction | Medium (5.0) | 80 | clean |
| 59 | `vmware-spring-cloud-gateway-3-0-7-3-1-x-3-1-1-rce-vulnerability-active-check` | env-34 | Spring Cloud Gateway 3.1.0 (Java / JVM) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (10.0) | 100 | clean |
| 60 | `weak-key-exchange-kex-algorithm-s-supported-ssh` | env-33 | libssh 0.8.1 (C / Native) | Cryptographic / TLS-SSH Weakness | `Mitigation` — TLS / SSH Crypto Hardening | Medium (5.3) | 80 | clean |
| 61 | `webmin-1-882-1-921-rce-vulnerability` | env-02 | Webmin (miniserv) (Perl) | Remote Code Execution (RCE) | `VendorFix` — Version / Component Upgrade | Critical (9.8) | 100 | clean |
| 62 | `webmin-1-930-xxe-vulnerability` | env-02 | Webmin (miniserv) (Perl) | XXE | `WillNotFix` — Unpatched / Compensating Mitigation (WillNotFix) | High (8.8) | 80 | clean |
| 63 | `webmin-1-941-rce-vulnerability` | env-02 | Webmin (miniserv) (Perl) | Remote Code Execution (RCE) | `WillNotFix` — Unpatched / Compensating Mitigation (WillNotFix) | High (7.8) | 80 | clean |
| 64 | `webmin-1-991-privilege-escalation-vulnerability` | env-02 | Webmin (miniserv) (Perl) | Privilege Escalation | `VendorFix` — Version / Component Upgrade | High (8.8) | 80 | clean |
| 65 | `webmin-1-994-multiple-vulnerabilities` | env-02 | Webmin (miniserv) (Perl) | Multiple Vulnerabilities | `WillNotFix` — Unpatched / Compensating Mitigation (WillNotFix) | Critical (9.6) | 80 | clean |
| 66 | `webmin-1-995-xss-vulnerability` | env-02 | Webmin (miniserv) (Perl) | Cross-Site Scripting (XSS) | `WillNotFix` — Unpatched / Compensating Mitigation (WillNotFix) | Medium (6.1) | 80 | clean |
| 67 | `webmin-2-003-xss-vulnerability` | env-02 | Webmin (miniserv) (Perl) | Cross-Site Scripting (XSS) | `VendorFix` — Version / Component Upgrade | Medium (6.1) | 80 | clean |
| 68 | `wordpress-6-5-private-information-exposure-vulnerability` | env-20 | WordPress 4.6 (Apache2/MySQL) (PHP) | Information Disclosure | `VendorFix` — Version / Component Upgrade | Medium (5.3) | 80 | clean |
| 69 | `yarn-escalation` | env-07 | Apache Hadoop YARN (Java / JVM) | Privilege Escalation | `VendorFix` — Version / Component Upgrade | High (8.8) | 80 | clean |
| 70 | `yarn-zip-slip` | env-07 | Apache Hadoop YARN (Java / JVM) | Zip Slip / Archive Traversal | `VendorFix` — Version / Component Upgrade | High (8.8) | 80 | clean |

---

## 4. Excluded Cases (43 Cases)

| Exclusion Category | Count |
|---|---:|
| `os_mismatch_tomcat_cluster_cap` | 28 |
| `cluster_downsampling` | 8 |
| `duplicate_product_mismatch` | 3 |
| `os_mismatch_windows_only` | 2 |
| `false_positive` | 1 |
| `cluster_downsampling_dup_cve` | 1 |

| # | Case ID | Env | Sev (CVSS) | Solution Type | Category | Reason |
|---:|---|---|---|---|---|---|
| 1 | `apache-tomcat-authentication-bypass-vulnerability-nov-2024-windows` | env-01 | Medium (6.4) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 2 | `apache-tomcat-cgi-security-constraint-bypass-vulnerability-may-2025-windows` | env-01 | Medium (5.0) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 3 | `apache-tomcat-directory-traversal-vulnerability-oct-2025-windows` | env-01 | High (7.1) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 4 | `apache-tomcat-dos-vulnerability-feb-2023-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 5 | `apache-tomcat-dos-vulnerability-jul-2024-windows` | env-01 | High (7.8) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 6 | `apache-tomcat-dos-vulnerability-jul-2025-windows` | env-01 | High (7.8) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 7 | `apache-tomcat-dos-vulnerability-jun-2020-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 8 | `apache-tomcat-dos-vulnerability-oct-2025-windows` | env-01 | Medium (4.9) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 9 | `apache-tomcat-dos-vulnerability-sep-2021-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 10 | `apache-tomcat-dos-vulnerability-sep-2024-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 11 | `apache-tomcat-http-2-vulnerability-dec-2020-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 12 | `apache-tomcat-http-2-vulnerability-oct-2020-windows` | env-01 | Medium (4.3) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 13 | `apache-tomcat-http-request-smuggling-vulnerability-jul-2021-windows` | env-01 | Medium (5.3) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 14 | `apache-tomcat-information-disclosure-vulnerability-jan-2021-windows` | env-01 | Medium (5.9) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 15 | `apache-tomcat-information-disclosure-vulnerability-jan-2024-windows` | env-01 | Medium (5.3) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 16 | `apache-tomcat-information-disclosure-vulnerability-mar-2021-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 17 | `apache-tomcat-information-disclosure-vulnerability-mar-2023-windows` | env-01 | Medium (4.3) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 18 | `apache-tomcat-multiple-dos-vulnerabilities-jul-2020-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 19 | `apache-tomcat-multiple-dos-vulnerabilities-jul-2025-windows` | env-01 | High (7.8) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 20 | `apache-tomcat-multiple-dos-vulnerabilities-mar-2024-windows` | env-01 | Medium (5.0) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 21 | `apache-tomcat-multiple-vulnerabilities-dec-2024-windows` | env-01 | Medium (5.0) | `VendorFix` | `os_mismatch_windows_only` | Windows-specific Tomcat flaw triggered on Linux OFBiz container (unapplicable on Debian 11). |
| 22 | `apache-tomcat-multiple-vulnerabilities-jun-2025-windows` | env-01 | High (7.8) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 23 | `apache-tomcat-multiple-vulnerabilities-oct-2023-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 24 | `apache-tomcat-rce-vulnerability-mar-2021-windows` | env-01 | High (7.0) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 25 | `apache-tomcat-rce-vulnerability-mar-2025-windows` | env-01 | Critical (9.8) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 26 | `apache-tomcat-rce-vulnerability-may-2020-windows` | env-01 | High (7.0) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 27 | `apache-tomcat-request-smuggling-vulnerability-oct-2022-windows` | env-01 | High (7.5) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 28 | `apache-tomcat-rewrite-rule-bypass-vulnerability-apr-2025-windows` | env-01 | Critical (9.8) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 29 | `apache-tomcat-untrusted-search-path-vulnerability-jun-2025-windows` | env-01 | High (7.8) | `VendorFix` | `os_mismatch_windows_only` | Windows-specific Tomcat flaw triggered on Linux OFBiz container (unapplicable on Debian 11). |
| 30 | `apache-tomcat-xss-vulnerability-jun-2022-windows` | env-01 | Medium (6.1) | `VendorFix` | `os_mismatch_tomcat_cluster_cap` | Downsampled OS-mismatched (-windows) embedded Tomcat 9.0.31 banner check on vulhub/ofbiz:17.12.01 (capped at 6 cross-platform representatives). |
| 31 | `brio-unix-directory-traversal` | env-06 | Medium (5.0) | `WillNotFix` | `duplicate_product_mismatch` | Redundant product-mismatched NVT on vulhub/vite:2.1.5 (kept hisilicon-encoder active check as sole Vite path-traversal representative). |
| 32 | `ion-p-ion-p-exe-directory-traversal-vulnerability` | env-06 | Medium (5.0) | `WillNotFix` | `duplicate_product_mismatch` | Redundant product-mismatched NVT on vulhub/vite:2.1.5 (kept hisilicon-encoder active check as sole Vite path-traversal representative). |
| 33 | `multiple-vendors-servlets-fetchfile-multiple-vulnerabilities-active-check` | env-06 | High (7.5) | `WillNotFix` | `duplicate_product_mismatch` | Redundant product-mismatched NVT on vulhub/vite:2.1.5 (kept hisilicon-encoder active check with explicit /etc/passwd proof and QoD=100). |
| 34 | `oscommerce-online-merchant-2-2-file-manager-php-remote-arbitrary-file-upload-vulnerability` | env-17 | Critical (10.0) | `Workaround` | `false_positive` | False positive: PHP osCommerce NVT triggered on Clojure/Java Metabase 0.40.4 SPA routing; recommended fix ('delete admin/file_manager.php') is non-existent and unactionable. |
| 35 | `owncloud-10-14-0-multiple-improper-input-validation-vulnerabilities` | env-03 | Medium (4.0) | `VendorFix` | `cluster_downsampling` | Downsampled ownCloud 10.12.1 cluster; redundant version-upgrade input validation check (retained owncloud-10-13-3). |
| 36 | `owncloud-10-15-1-information-disclosure-vulnerability` | env-03 | Medium (5.0) | `VendorFix` | `cluster_downsampling` | Downsampled ownCloud 10.12.1 cluster; redundant passive info disclosure (retained active check Nov 2023). |
| 37 | `owncloud-10-15-3-multiple-vulnerabilities` | env-03 | High (8.0) | `VendorFix` | `cluster_downsampling` | Downsampled ownCloud 10.12.1 cluster; redundant version-upgrade multiple-vuln check (retained owncloud-10-15-0). |
| 38 | `webmin-1-930-rce-vulnerability` | env-02 | High (8.8) | `VendorFix` | `cluster_downsampling_dup_cve` | Downsampled Webmin 1.910 cluster; shares CVE-2019-15642 with retained webmin-1-930-xxe-vulnerability. |
| 39 | `webmin-1-941-multiple-xss-vulnerabilities` | env-02 | Medium (6.1) | `VendorFix` | `cluster_downsampling` | Downsampled Webmin 1.910 cluster; redundant VendorFix XSS (retained webmin-2-003-xss-vulnerability). |
| 40 | `webmin-1-941-rce-vulnerability-113409` | env-02 | High (8.8) | `WillNotFix` | `cluster_downsampling` | Downsampled Webmin 1.910 cluster; redundant WillNotFix RCE (retained webmin-1-941-rce-vulnerability). |
| 41 | `webmin-1-983-rce-vulnerability` | env-02 | High (8.8) | `WillNotFix` | `cluster_downsampling` | Downsampled Webmin 1.910 cluster; redundant WillNotFix RCE (retained webmin-1-941-rce-vulnerability). |
| 42 | `webmin-1-984-multiple-vulnerabilities` | env-02 | High (8.8) | `VendorFix` | `cluster_downsampling` | Downsampled Webmin 1.910 cluster; redundant VendorFix multiple-vuln check on same image. |
| 43 | `webmin-1-997-xss-vulnerability` | env-02 | Critical (9.8) | `VendorFix` | `cluster_downsampling` | Downsampled Webmin 1.910 cluster; redundant VendorFix XSS (retained webmin-2-003-xss-vulnerability). |
