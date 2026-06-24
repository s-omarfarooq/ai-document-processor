param location string
param name string
param tags object = {}
param serviceId string
param subnetId string
param groupIds array = []
// Single DNS zone (existing callers). Optional when dnsZoneIds is provided.
param dnsZoneId string = ''
// Multiple DNS zones (e.g. AI Foundry needs cognitiveservices + openai + ai.azure.com zones).
// When provided, takes precedence over dnsZoneId.
param dnsZoneIds array = []

// Effective zone IDs: prefer explicit array, fall back to single ID, filter out empty strings
var effectiveZoneIds = filter(
  !empty(dnsZoneIds) ? dnsZoneIds : [dnsZoneId],
  id => !empty(id)
)

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    subnet: {
      id: subnetId
    }
    privateLinkServiceConnections: [
      {
        name: 'privatelinkServiceonnection'
        properties: {
          privateLinkServiceId: serviceId
          groupIds: groupIds
        }
      }
    ]
  }
}

// Only create the DNS zone group when at least one valid zone ID is supplied.
// When reusing an existing VNet with centrally-managed DNS zones the caller
// may omit zone IDs – DNS records are managed externally in that case.
resource privateDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = if (!empty(effectiveZoneIds)) {
  parent: privateEndpoint
  name: '${name}-group'
  properties: {
    privateDnsZoneConfigs: [for (zoneId, i) in effectiveZoneIds: {
      name: 'config${i + 1}'
      properties: {
        privateDnsZoneId: zoneId
      }
    }]
  }
}

output name string = privateEndpoint.name
