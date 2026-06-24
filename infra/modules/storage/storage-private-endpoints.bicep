@description('Name of the resource.')
param name string
@description('Location to deploy the resource. Defaults to the location of the resource group.')
param location string = resourceGroup().location
@description('Tags for the resource.')
param tags object = {}

@description('Resource ID of the subnet to attach private endpoints to.')
param subnetId string

@description('Resource group that contains the private DNS zones. Defaults to the current resource group.')
param dnsZoneResourceGroupName string = resourceGroup().name

@description('When true, no DNS zone groups are attached to the private endpoints (e.g. DNS is managed externally by a Private Resolver).')
param skipDnsZoneGroup bool = false

var abbrs = loadJsonContent('../../abbreviations.json')
var roles = loadJsonContent('../../roles.json')

resource storage 'Microsoft.Storage/storageAccounts@2023-01-01' existing = {
  name: name
}

resource blobDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  scope: resourceGroup(dnsZoneResourceGroupName)
  name: 'privatelink.blob.${environment().suffixes.storage}'
}

resource tableDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  scope: resourceGroup(dnsZoneResourceGroupName)
  name: 'privatelink.table.${environment().suffixes.storage}'
}

resource queueDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  scope: resourceGroup(dnsZoneResourceGroupName)
  name: 'privatelink.queue.${environment().suffixes.storage}'
}

resource fileDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' existing = {
  scope: resourceGroup(dnsZoneResourceGroupName)
  name: 'privatelink.file.${environment().suffixes.storage}'
}

module storageblobpe '../network/private-endpoint.bicep' = {
  name: '${name}-storage-blob-pe'
  params: {
    location: location
    name: '${name}${abbrs.storage.storageAccount}${abbrs.security.privateEndpoint}blob'
    tags: tags
    subnetId: subnetId
    serviceId: storage.id
    groupIds: ['blob']
    dnsZoneId: skipDnsZoneGroup ? '' : blobDnsZone.id
  }
}

module storagetablepe '../network/private-endpoint.bicep' = {
  name: '${name}-storage-table-pe'
  params: {
    location: location
    name: '${name}${abbrs.storage.storageAccount}${abbrs.security.privateEndpoint}table'
    tags: tags
    subnetId: subnetId
    serviceId: storage.id
    groupIds: ['table']
    dnsZoneId: skipDnsZoneGroup ? '' : tableDnsZone.id
  }
}

module storagequeuepe '../network/private-endpoint.bicep' = {
  name: '${name}-storage-queue-pe'
  params: {
    location: location
    name: '${name}${abbrs.storage.storageAccount}${abbrs.security.privateEndpoint}queue'
    tags: tags
    subnetId: subnetId
    serviceId: storage.id
    groupIds: ['queue']
    dnsZoneId: skipDnsZoneGroup ? '' : queueDnsZone.id
  }
}

module storagefilepe '../network/private-endpoint.bicep' = {
  name: '${name}-storage-file-pe'
  params: {
    location: location
    name: '${name}${abbrs.storage.storageAccount}${abbrs.security.privateEndpoint}file'
    tags: tags
    subnetId: subnetId
    serviceId: storage.id
    groupIds: ['file']
    dnsZoneId: skipDnsZoneGroup ? '' : fileDnsZone.id
  }
}
