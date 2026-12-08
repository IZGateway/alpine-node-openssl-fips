## MODIFIED Requirements

### Requirement: Beats Version Detection

The Beats version passed to the CVE report job SHALL be the version the build
job resolved. The build job SHALL confirm that version by running the built
image locally: `filebeat version` and `metricbeat version` SHALL both report
it, and the build SHALL fail if either differs. The confirmed version SHALL be
passed as a job output to the CVE report job.

#### Scenario: Version capture
- **WHEN** the image is built with --load
- **THEN** the build job runs `filebeat version` and `metricbeat version` in the image, confirms that both report the resolved version, and sets that version as a job output consumed by the beats-cve-report job

#### Scenario: Installed version differs
- **WHEN** Filebeat or Metricbeat in the built image reports a version other than the resolved version
- **THEN** the build job fails and no version is passed to the beats-cve-report job
