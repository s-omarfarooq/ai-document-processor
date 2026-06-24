# EPCO Customisation — Change Log

> **Document Purpose:** Full record of every code change made to this workspace  
> **Base Repository:** https://github.com/s-omarfarooq/ai-document-processor  
> **Customer Environment:** EP County (`epco-genai`)  
> **Prepared by:** EPCO Delivery Team  
> **Last Updated:** June 2026

---

## Summary

Six files were modified from the upstream repository. All changes address a single overarching requirement:

> **Deploying into an existing, customer-managed Virtual Network (VNet reuse) with network isolation enabled, while the upstream code only supported creating a brand-new VNet.**

A secondary requirement was **skipping the VM Custom Script Extension (CSE)** because the VM has no outbound internet access, so Chocolatey/GitHub downloads cannot succeed during provisioning.

---

## Chronological Change Log

---

### Change 1 — `infra/main.parameters.json`

**When:** First deployment attempt  
**Error triggered:**
- `AZURE_DEPLOY_VM_CSE` environment variable had no corresponding parameter — the CSE was always executed with no way to disable it from `azd` environment settings  
- `AZURE_VM_ANTI_MALWARE` was similarly wired in the `.env` file but not plumbed into the parameters, causing the antimalware extension to always run even in isolated networks  
- Five subnet/DNS zone names set in `.env` (`EXISTING_AI_SUBNET_NAME`, `EXISTING_APP_INT_SUBNET_NAME`, `EXISTING_APP_SERVICES_SUBNET_NAME`, `EXISTING_DATABASE_SUBNET_NAME`, `EXISTING_DNS_ZONE_RG_NAME`) had no parameter bindings so they were silently ignored

**Fix applied:**

| Parameter added | Maps to env var | Purpose |
|---|---|---|
| `deployVmCse` | `${AZURE_DEPLOY_VM_CSE}` | Toggle CSE on/off without re-provisioning the VM |
| `vmAntiMalware` | `${AZURE_VM_ANTI_MALWARE}` | Disable antimalware in isolated VNets |
| `existingAiSubnetName` | `${EXISTING_AI_SUBNET_NAME}` | Name of AI/PE subnet in existing VNet |
| `existingAppIntSubnetName` | `${EXISTING_APP_INT_SUBNET_NAME}` | Name of VNet-integration subnet |
| `existingAppServicesSubnetName` | `${EXISTING_APP_SERVICES_SUBNET_NAME}` | Name of App Services subnet |
| `existingDatabaseSubnetName` | `${EXISTING_DATABASE_SUBNET_NAME}` | Name of database PE subnet |
| `existingDnsZoneResourceGroupName` | `${EXISTING_DNS_ZONE_RG_NAME}` | Resource group of existing private DNS zones |

**Files changed:** `infra/main.parameters.json`

---

### Change 2 — `infra/main.bicep` — CSE skip parameter

**When:** First deployment attempt into network-isolated environment  
**Error triggered:**  
The VM Custom Script Extension (`cse` resource) downloads and executes `install.ps1` from GitHub at provisioning time. In a network-isolated VNet with no outbound internet access:

```
Invoke-WebRequest : The request was aborted: The connection was closed unexpectedly.
```

Chocolatey, GitHub, and npm downloads all fail. The entire Bicep deployment marks the CSE as failed and rolls back the VM resource.

**Fix applied:**  
Added `deployVmCse` boolean parameter (default `true` for backward compatibility). The CSE resource is now conditional:

```bicep
// Before
resource cse ... = if (_deployVM && _networkIsolation) {

// After
resource cse ... = if (_deployVM && _networkIsolation && _deployVmCse) {
```

Setting `azd env set AZURE_DEPLOY_VM_CSE false` before provisioning completely skips the CSE while still deploying the VM, Bastion, and all other resources.

**Files changed:** `infra/main.bicep`

---

### Change 3 — `infra/main.bicep` — Existing VNet subnet ID resolution

**When:** Second provisioning attempt with `VNET_REUSE=true`  
**Error triggered:**  
When `vnetReuse=true`, the upstream code skipped the `vnet` Bicep module entirely (all modules had `&& !_vnetReuse` in their `if` condition). This meant **no private endpoints were deployed at all** — the Function App, Key Vault, Cosmos DB, Storage, App Config, and AI Foundry were all left with public endpoints only, defeating the purpose of network isolation.

Additionally, every module that passed a `subnetId` referenced `vnet.outputs.aiSubId` directly. When the vnet module is conditionally skipped, Bicep throws:

```
BCP188: The 'vnet' module was conditionally deployed and its outputs can only be referenced within another conditional expression.
```

**Fix applied:**  
Added computed helper variables that resolve subnet resource IDs correctly for **both** new-VNet and VNet-reuse deployments:

```bicep
var _aiSubnetId = _networkIsolation
  ? (_vnetReuse
      ? resourceId(_existingVnetRG, 'Microsoft.Network/virtualNetworks/subnets',
                   _existingVnetNameResolved, existingAiSubnetName)
      : vnet.outputs.aiSubId)
  : ''
```

Same pattern for `_appServicesSubnetId`, `_databaseSubnetId`, `_appIntSubnetId`, and `_vnetId`.

All `subnetId:` parameter values throughout `main.bicep` now use these variables instead of `vnet.outputs.*` directly.

**Files changed:** `infra/main.bicep`

---

### Change 4 — `infra/main.bicep` — Private endpoint + DNS zone group for VNet reuse

**When:** Third provisioning attempt  
**Error triggered:**  
All private endpoint modules (`keyvaultpe`, `cosmospe`, `appConfigPe`, `storagePe`, `processingFunctionAppPe`, `aiFoundryPe`, `logAnalyticsPe`) had `&& !_vnetReuse` in their `if` condition:

```bicep
// Upstream — PEs are completely skipped when vnetReuse=true
module keyvaultpe ... = if (_networkIsolation && !_vnetReuse) {
```

Result: no private endpoints are created when reusing an existing VNet — resources remain publicly accessible and internal DNS resolution fails.

**Why no DNS zone groups for VNet reuse:**  
The customer uses a centrally-managed **Azure DNS Private Resolver** in the hub VNet. DNS records are registered by the resolver, not by Private DNS Zone groups attached to individual endpoints. Attaching zone groups would attempt to look up zones that may not exist as standard Azure Private DNS Zones in the deployment subscription, causing:

```
PrivateDnsZoneGroupsNotSupported: DNS zone group configuration is not supported for this endpoint.
```

**Fix applied:**

1. Removed `&& !_vnetReuse` from all private endpoint module conditions — PEs are now always deployed when `_networkIsolation=true`
2. Added DNS zone ID variables that return `''` (empty) when `_vnetReuse=true`:

```bicep
// DNS zone IDs — empty when VNet is reused (DNS managed by Private Resolver)
var _vaultDnsZoneId     = _vnetReuse ? '' : (_networkIsolation ? vaultDnsZone.outputs.id : '')
var _blobDnsZoneId      = _vnetReuse ? '' : (_networkIsolation ? blobDnsZone.outputs.id  : '')
// ... same for all other zones
```

3. The `private-endpoint.bicep` module (Change 6 below) skips the DNS zone group when the zone ID is empty.

**Files changed:** `infra/main.bicep`

---

### Change 5 — `infra/main.bicep` — Azure Monitor Private Link Scope and DNS zone VNet link fix

**When:** Alongside Change 4  
**Errors triggered:**

**5a — AMPLS skipped for VNet reuse:**  
`azureMonitorPrivateLinkScope` and `logAnalyticsPe` were conditioned `&& !_vnetReuse`. Application Insights and Log Analytics always require the AMPLS private endpoint for private monitoring regardless of VNet origin.

```
Error: Application Insights telemetry endpoint unreachable from private VNet
```

Fix: Removed `!_vnetReuse` — AMPLS and its PE are now always created when `_networkIsolation=true`.

**5b — DNS zone VNet link using `vnet.outputs.name`:**  
All DNS zone modules passed `vnet.outputs.name` as `virtualNetworkName`. When `vnetReuse=true` (vnet module conditionally skipped), this causes a Bicep compile error:

```
BCP188: 'vnet.outputs.name' cannot be referenced outside a conditional expression
```

Fix: Changed all references to `_vnetName` variable which is always resolved regardless of whether the vnet module is deployed.

**5c — Bastion deployed into existing VNet:**  
`testVmBastionHost` did not have `!_vnetReuse`. This caused a conflict: the customer's hub VNet already has a Bastion host. Deploying a second one into the same VNet fails with:

```
BastionHostAlreadyExistsInSubnet: A Bastion host already exists in the specified subnet.
```

Fix: Added `&& !_vnetReuse` to Bastion module condition.

**5d — `subnets` map crash when network isolation is off:**  
The `subnets` variable called `vnet.outputs.subnets` unconditionally. With `_networkIsolation=false` the vnet module is not deployed, causing a null-reference error.

Fix: Made `subnets` conditional:
```bicep
var subnets = _networkIsolation ? reduce(map(vnet.outputs.subnets, ...)) : {}
```

**Files changed:** `infra/main.bicep`

---

### Change 6 — `infra/modules/network/private-endpoint.bicep` — Conditional DNS zone group

**When:** Alongside Change 4  
**Error triggered:**  
When the DNS zone ID variables return `''` (VNet reuse, Change 4), the upstream `privateDnsZoneGroup` resource was still unconditionally created:

```bicep
// Upstream — always creates zone group even with empty IDs
resource privateDnsZoneGroup ... = {
  properties: {
    privateDnsZoneConfigs: [for id in effectiveZoneIds: { ... }]
  }
}
```

With empty IDs, the ARM API returns:
```
InvalidResourceReference: The resource id '' is not valid.
```

Additionally, `effectiveZoneIds` did not filter out empty strings, so an empty `dnsZoneId` would still be included in the array.

**Fix applied:**

```bicep
// Filter empty strings from effective zone IDs
var effectiveZoneIds = filter(
  !empty(dnsZoneIds) ? dnsZoneIds : [dnsZoneId],
  id => !empty(id)
)

// Only create zone group when at least one valid zone ID exists
resource privateDnsZoneGroup ... = if (!empty(effectiveZoneIds)) {
  ...
}
```

**Files changed:** `infra/modules/network/private-endpoint.bicep`

---

### Change 7 — `infra/modules/network/vnet.bicep` — NSG conditional creation

**When:** VNet reuse deployment  
**Error triggered:**  
When `vnetReuse=true`, the vnet module is still executed (Change 3 removed the `!_vnetReuse` condition on the module itself so it can output existing subnet IDs). However, the module unconditionally created new Network Security Groups (`aiNsg`, `appIntNsg`, `appServicesNsg`, `databaseNsg`, `bastionNsg`):

```
AlreadyExists: A resource with the same name already exists in the resource group.
```

Or, if names were different, new NSGs were attached to existing subnets, overriding the customer's existing subnet NSG associations.

Additionally, NSG `.id` references in the subnet definition array caused:
```
BCP318: The 'aiNsg' resource was conditionally deployed and its id must be accessed via '!'
```

**Fix applied:**

1. Added `if (!vnetReuse)` to all five NSG resource declarations
2. Used null-safe accessor `!` for NSG `.id` references inside subnet definitions:

```bicep
networkSecurityGroup: {
  id: aiNsg!.id   // safe: only evaluated when vnetReuse=false
}
```

**Files changed:** `infra/modules/network/vnet.bicep`

---

### Change 8 — `infra/modules/storage/storage-private-endpoints.bicep` — Subnet ID parameterization + cross-RG DNS zones

**When:** Storage PE deployment with VNet reuse  
**Errors triggered:**

**8a — Hardcoded subnet name lookup:**  
The upstream module resolved the subnet ID by loading the full VNet resource and looking up `subnets['aiSubnet'].id`. In the customer's environment the subnet is named `ai-endpoints`, not `aiSubnet`. This caused a `null` reference:

```
KeyNotFoundException: The given key 'aiSubnet' was not present in the dictionary.
```

**8b — DNS zones in wrong resource group:**  
The upstream module used `existing` resource references without a `scope`, defaulting to the current deployment resource group. The customer's private DNS zones live in `rg-epco-fgt-az-comm` (the hub resource group), not in `rg-epco-genai-ai-doc-proc`. This caused:

```
ResourceNotFound: The resource 'privatelink.blob.core.windows.net' was not found.
```

**Fix applied:**

1. Replaced `vnetName string` parameter with `subnetId string` (pre-computed correctly in `main.bicep`)
2. Added `dnsZoneResourceGroupName string` parameter — DNS zone `existing` references now use `scope: resourceGroup(dnsZoneResourceGroupName)`
3. Added `skipDnsZoneGroup bool` parameter — when `true`, all DNS zone IDs are passed as `''` so the PE module skips zone group creation (handled by Change 6)
4. Removed the VNet `existing` resource reference and the `subnets` map entirely

```bicep
// Before
param vnetName string
resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = { name: vnetName }
subnetId: subnets['aiSubnet'].id

// After
param subnetId string
param dnsZoneResourceGroupName string = resourceGroup().name
param skipDnsZoneGroup bool = false
subnetId: subnetId
dnsZoneId: skipDnsZoneGroup ? '' : blobDnsZone.id
```

**Files changed:** `infra/modules/storage/storage-private-endpoints.bicep`

---

### Change 9 — `infra/modules/db/cosmos.bicep` — Remove Analytical Storage

**When:** Cosmos DB provisioning  
**Error triggered:**  
`enableAnalyticalStorage: true` and `analyticalStorageTtl` settings on the `conversationhistory` and `models` containers require the **Azure Synapse Link** feature, which is not available on all subscription tiers and must be enabled at the account level before containers are created. The EPCO subscription returned:

```
BadRequest: Analytical store is not supported for this account. 
Enable analytical store at the account level before creating containers with analytical storage.
```

**Fix applied:**  
Removed `enableAnalyticalStorage: true` from the account resource and removed `analyticalStorageTtl` from both container resources. Standard indexed storage is used instead.

**Files changed:** `infra/modules/db/cosmos.bicep`

---

## Quick Reference — Files Changed

| File | Changes | Errors Fixed |
|---|---|---|
| `infra/main.parameters.json` | Added 7 new parameter bindings | Missing env var wiring |
| `infra/main.bicep` | CSE toggle; VNet reuse subnet ID resolution; PE conditions; DNS zone conditions; Bastion guard; subnets null guard; vnet name fix; AMPLS fix | CSE internet failure; BCP188 errors; no PEs on VNet reuse; Bastion conflict; null ref |
| `infra/modules/network/private-endpoint.bicep` | Filter empty DNS zone IDs; make zone group conditional | InvalidResourceReference on empty zone ID |
| `infra/modules/network/vnet.bicep` | NSGs conditional on `!vnetReuse`; null-safe `!` accessor | AlreadyExists; BCP318 |
| `infra/modules/storage/storage-private-endpoints.bicep` | Replace `vnetName` with `subnetId`; cross-RG DNS zones; `skipDnsZoneGroup` flag | Hardcoded subnet name; wrong DNS zone RG |
| `infra/modules/db/cosmos.bicep` | Remove analytical storage | BadRequest — Synapse Link not available |

---

## Environment Variables Required (EPCO-specific)

The following variables must be set in the AZD environment (`.azure/epco-genai/.env`) before running `azd provision`:

```bash
AZURE_DEPLOY_VM_CSE=false             # Skip CSE (no internet in isolated VNet)
AZURE_VM_ANTI_MALWARE=false           # Skip antimalware (same reason)
VNET_REUSE=true                       # Use existing hub VNet
VNET_NAME=epco-fgt-az-comm-vnet
VNET_RESOURCE_GROUP_NAME=rg-epco-fgt-az-comm
EXISTING_AI_SUBNET_NAME=ai-endpoints
EXISTING_APP_INT_SUBNET_NAME=ai-app-integration
EXISTING_APP_SERVICES_SUBNET_NAME=ai-app-services
EXISTING_DATABASE_SUBNET_NAME=ai-data-endpoints
EXISTING_DNS_ZONE_RG_NAME=rg-epco-fgt-az-comm
```
