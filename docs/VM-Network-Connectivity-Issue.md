# VM Network Connectivity Issue – Azure Portal & Azure CLI Access Blocked

**Date:** June 17, 2026  
**Reported By:** EPLASO Team  
**VM Host Name:** vm-gursq3fmk4tx  
**Status:** Under Investigation – Access Blocked

---

## Summary

We are currently unable to access the **Azure Portal** (`portal.azure.com`) and cannot run Azure CLI / Azure PowerShell commands that require authentication (e.g., `az login`, ARM API calls) from the deployed VM. DNS resolution is working correctly, but all outbound traffic to Azure public endpoints is being dropped after leaving the local network gateway.

We have performed an extensive set of network diagnostics on the VM and are sharing the findings below to assist with further troubleshooting.

---

## VM Network Configuration

| Property               | Value                                              |
|------------------------|----------------------------------------------------|
| Host Name              | vm-gursq3fmk4tx                                    |
| IPv4 Address           | 10.192.4.31                                        |
| Subnet Mask            | 255.255.255.192                                    |
| Default Gateway        | 10.192.4.1                                         |
| DNS Server             | 168.63.129.16 (Azure DNS)                          |
| DHCP Enabled           | Yes                                                |
| DNS Suffix             | ki5c1yjcl1xerookv4c3tga25d.jx.internal.cloudapp.net |
| Network Adapter        | Microsoft Hyper-V Network Adapter                  |

---

## Diagnostic Steps Performed

### 1. Network Configuration (`ipconfig /all`)
> **Screenshot:** `ipconfig-all.png`

Confirmed the VM has a valid private IP (`10.192.4.31`), DHCP-assigned, with Azure DNS (`168.63.129.16`) and default gateway `10.192.4.1`. No VPN or additional network adapters are present — only the Hyper-V adapter and the loopback interface.

---

### 2. Routing Table (`route print`)
> **Screenshot:** `route-print.png`

The IPv4 routing table shows a single default route (`0.0.0.0/0`) via gateway `10.192.4.1` on interface `10.192.4.31`. No custom or persistent routes are configured. Traffic to all external destinations should egress through this single gateway.

---

### 3. DNS Resolution – Azure Portal (`nslookup portal.azure.com`)
> **Screenshot:** `nslookup-portal.png`

DNS resolution **succeeds**. `portal.azure.com` correctly resolves to `150.171.84.39` via the Azure DNS server (`168.63.129.16`). This rules out a DNS configuration issue.

---

### 4. DNS Resolution – Azure Login (`nslookup login.microsoftonline.com`)
> **Screenshot:** `nslookup-login.png`

DNS resolution **succeeds**. `login.microsoftonline.com` resolves correctly to multiple public IPs (e.g., `40.126.28.11`, `20.190.135.3`, etc.). Again, no DNS issue.

---

### 5. ICMP Connectivity Test – Azure Login (`ping login.microsoftonline.com`)
> **Screenshot:** `ping-login.png`

**100% packet loss.** All 4 ICMP packets timed out when pinging `login.microsoftonline.com` (resolved to `20.190.135.5`). This confirms that while DNS is functional, actual IP-level traffic to Azure endpoints is being blocked or dropped.

---

### 6. Proxy Configuration – WinHTTP (`netsh winhttp show proxy`)
> **Screenshot:** `netsh-proxy-show.png`

WinHTTP is configured for **direct access** (no proxy server). This rules out a WinHTTP proxy misconfiguration as the cause.

---

### 7. Proxy Import from IE (`netsh winhttp import proxy source=ie`)
> **Screenshot:** `netsh-proxy-import.png`

Importing proxy settings from Internet Explorer also shows **direct access** — no proxy is configured in IE either. Proxy is not the issue.

---

### 8. Internet Explorer / LAN Proxy Settings
> **Screenshot:** `ie-lan-settings.png`

Confirmed via the IE LAN Settings dialog:
- **Automatically detect settings**: Enabled
- **Automatic configuration script**: Not configured
- **Proxy server**: Not enabled

No proxy is configured at the browser/OS level.

---

### 9. Windows HOSTS File
> **Screenshot:** `hosts-file.png`

The `C:\Windows\System32\drivers\etc\hosts` file is the default unmodified Windows HOSTS file. No custom hostname-to-IP overrides are present that could redirect or block Azure endpoint traffic.

---

### 10. Traceroute – Azure Login (`tracert login.microsoftonline.com`)
> **Screenshot:** `tracert-login.png`

Traceroute reveals:
- **Hop 1:** `10.192.1.4` (<1 ms) — First router/gateway hop
- **Hop 2:** `169.254.211.1` (~25 ms) — Link-local address, likely an internal network appliance or virtual gateway
- **Hops 3–30:** All **Request timed out**

Traffic leaves the VM and reaches an internal appliance at `169.254.211.1`, but goes no further. This strongly suggests the traffic is being **intercepted or blocked by a network security appliance, NSG, or firewall** downstream.

---

### 11. Routing Diagnostics (`TNC portal.azure.com -DiagnoseRouting`)
> **Screenshot:** `tnc-diagnose-routing.png`

`Test-NetConnection` with `-DiagnoseRouting` reports:
- **RouteDiagnosticsSucceeded**: `True`
- **SelectedNetRoute**: `0.0.0.0/0` via Next Hop `10.192.4.1`
- **SelectedSourceAddress**: `10.192.4.31`

The OS-level routing is correctly configured and the route selection is working. The blockage is occurring at the **network infrastructure level**, not within the VM itself.

---

### 12. Full Traceroute – Azure Portal (`tracert -d portal.azure.com`)
> **Screenshot:** `tracert-portal.png`

Full 30-hop traceroute to `portal.azure.com` (150.171.84.39):
- **Hop 1:** `10.192.1.4` (<1 ms)
- **Hop 2:** `169.254.211.1` (~23–31 ms)
- **Hops 3–30:** All **Request timed out**

Consistent with the login traceroute — traffic is being **silently dropped** after `169.254.211.1`. This is not a transient issue; it is a persistent network-level block.

---

## Root Cause Analysis

Based on all diagnostics, the issue is **not** caused by:
- DNS misconfiguration (DNS resolves correctly)
- Proxy settings (no proxy configured)
- HOSTS file overrides (default file, no custom entries)
- VM routing configuration (routing table and route diagnostics are correct)

The issue **is** consistent with:
- **An Azure Network Security Group (NSG)** on the VM's subnet or NIC blocking outbound traffic to internet/Azure endpoints
- **A User Defined Route (UDR)** forcing traffic through a firewall or NVA (Network Virtual Appliance) that is dropping the packets
- **Azure Firewall or a third-party NVA** in the network path that is blocking outbound HTTPS/HTTP traffic to Azure public endpoints
- **Outbound internet access not configured** on the Virtual Network (e.g., no NAT Gateway, no public IP, and the UDR routes all traffic to an appliance that blocks it)

The presence of `169.254.211.1` as the second hop (a link-local address) is a strong indicator of a **virtual network appliance or Azure infrastructure component** intercepting traffic.

---

## Recommended Next Steps

Please check the following on the Azure networking side:

1. **Review NSG rules** on the VM's subnet and NIC — confirm outbound rules allow traffic to `AzureCloud` and `Internet` service tags on ports 443 and 80.
2. **Check for User Defined Routes (UDRs)** on the subnet — if a `0.0.0.0/0` UDR is routing traffic to a firewall/NVA, confirm that appliance permits outbound Azure traffic.
3. **Review Azure Firewall / NVA rules** — if traffic is routed through a firewall, ensure application rules allow `*.azure.com`, `*.microsoft.com`, `login.microsoftonline.com`, and `management.azure.com`.
4. **Verify outbound internet access** — confirm the VNet has a valid outbound path (NAT Gateway, Azure Firewall with SNAT, or a public IP on the VM).
5. **Check Azure Firewall diagnostic logs** for dropped packets from `10.192.4.31`.

---

## Attached Screenshots

| # | File | Command / Action |
|---|------|-----------------|
| 1 | `ipconfig-all.png` | `ipconfig /all` — VM network configuration |
| 2 | `route-print.png` | `route print` — IPv4/IPv6 routing table |
| 3 | `nslookup-portal.png` | `nslookup portal.azure.com` — DNS resolution |
| 4 | `nslookup-login.png` | `nslookup login.microsoftonline.com` — DNS resolution |
| 5 | `ping-login.png` | `ping login.microsoftonline.com` — 100% packet loss |
| 6 | `netsh-proxy-show.png` | `netsh winhttp show proxy` — No proxy configured |
| 7 | `netsh-proxy-import.png` | `netsh winhttp import proxy source=ie` — No proxy |
| 8 | `ie-lan-settings.png` | IE LAN Settings — No proxy, auto-detect only |
| 9 | `hosts-file.png` | Windows HOSTS file — Default, no custom entries |
| 10 | `tracert-login.png` | `tracert login.microsoftonline.com` — Drops at hop 3 |
| 11 | `tnc-diagnose-routing.png` | `TNC portal.azure.com -DiagnoseRouting` — Route OK |
| 12 | `tracert-portal.png` | `tracert -d portal.azure.com` — Drops at hop 3 |

---

*Please share any relevant NSG, UDR, or firewall configuration details so we can work together to resolve the connectivity issue. We are happy to run additional diagnostics if needed.*
