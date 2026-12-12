# Reporting a security concern

Use **Security → Report a vulnerability** on the GitHub repository to contact the maintainers privately. Please keep details out of public issues and pull requests.

Include the affected version or commit, macOS version, the relevant component, and whether the optional fan helper is installed. Share the smallest example that explains the issue. Remove personal paths, device identifiers, account details and credentials. Please do not attempt to reproduce a report by disabling cooling or stressing hardware.

## Privileged component

The Vitals Monitor download excludes the helper, fan controls and SMC write operations. The full source build runs monitoring without administrator privileges. The optional helper is installed separately with administrator approval. It runs with root privileges and accepts fan commands from any local account. Avoid installing it on shared computers.

To remove it, select **Automatic** and use **Settings → Sensors → Remove…** before deleting the app. If the app reports a failed reset, use **Retry Automatic** and confirm that automatic control has been restored.
