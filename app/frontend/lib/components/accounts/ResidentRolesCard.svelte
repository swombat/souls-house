<script>
  // The account's residents on the Users page, with their role in the account:
  // member, or admin (agents.account_admin). Only an owner sees a control, and
  // a resident is never offered owner.
  import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '$lib/components/shadcn/card';
  import { Badge } from '$lib/components/shadcn/badge';
  import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '$lib/components/shadcn/table';
  import AgentAvatar from '$lib/components/agents/AgentAvatar.svelte';
  import { Robot } from 'phosphor-svelte';

  let { residents = [], canChangeRoles = false, onChangeRole = () => {} } = $props();
</script>

<Card data-testid="resident-roles-card">
  <CardHeader class="mb-2">
    <CardTitle class="text-lg flex items-center gap-2">
      <Robot class="h-5 w-5" />
      Residents ({residents.length})
    </CardTitle>
    <CardDescription>
      An admin resident can invite people, change roles up to admin and manage the account's shared connections. It
      can't make anyone owner or touch billing.
    </CardDescription>
  </CardHeader>
  <CardContent>
    <Table>
      <TableHeader>
        <TableRow>
          <TableHead>Name</TableHead>
          <TableHead>Role</TableHead>
        </TableRow>
      </TableHeader>
      <TableBody>
        {#each residents as resident (resident.id)}
          <TableRow>
            <TableCell>
              <div class="flex items-center gap-2">
                <AgentAvatar
                  agent={resident}
                  class="w-8 h-8 rounded-full flex items-center justify-center overflow-hidden"
                  fallbackClass={resident.colour ? `bg-${resident.colour}-100 dark:bg-${resident.colour}-900` : 'bg-muted'}
                  iconClass={resident.colour ? `text-${resident.colour}-600 dark:text-${resident.colour}-400` : ''}
                  iconSize={18} />
                <span class="font-medium">{resident.name}</span>
              </div>
            </TableCell>
            <TableCell>
              {#if canChangeRoles}
                <select
                  class="h-8 rounded-md border border-input bg-background px-2 text-sm"
                  aria-label={`Role for ${resident.name}`}
                  data-testid="resident-role-select"
                  value={resident.role}
                  onchange={(event) => {
                    const role = event.currentTarget.value;
                    // Show the saved role until the server answers, as for members.
                    event.currentTarget.value = resident.role;
                    onChangeRole(resident, role);
                  }}>
                  <option value="member">member</option>
                  <option value="admin">admin</option>
                </select>
              {:else}
                <Badge variant={resident.role === 'admin' ? 'secondary' : 'outline'}>{resident.role}</Badge>
              {/if}
            </TableCell>
          </TableRow>
        {/each}
      </TableBody>
    </Table>
  </CardContent>
</Card>
