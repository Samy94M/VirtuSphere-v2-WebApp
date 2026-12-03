# ADR-0036: VM identity and the standalone-ESXi support boundary

- Status: Accepted
- Date: 2026-08-08

## Context

Every deploy playbook addressed a VM by `name` and folder `/`. In particular,
`vmware_guest state: present` can treat an existing namesake as its target and
align hardware settings. The MAC callback also resolved its portal row by name.
A VM created elsewhere could therefore be changed, or could donate MAC and
lifecycle state to an unrelated portal record, without any durable identity
being compared.

VirtuSphere also displayed partial vCenter inventory, while production deploy
semantics assume one directly connected standalone ESXi host: one implicit
`ha-datacenter`, the root VM folder, host-local capacity and host autostart.

## Decision

The vSphere `instance_uuid` is the durable VM identity. `vm_moid` is stored as
the current managed-object handle but is not an identity: unregistering and
registering the same VM may change it. Both columns are nullable and receive no
guessed backfill. Inventory mirrors name, UUID and MOID; export learns them from
the live module response.

A cached namesake blocks queueing unless its instance UUID matches the portal
row. The explicit **Adopt identity** action is the only way to bind a pre-existing
namesake. It requires VM-write permission, the shared confirmation dialog, the
mission lock and an idle mission. It copies only UUID and MOID; it changes no
hardware, power state, interface or job.

The host is checked again at execution time. Create lists the live VMs and
allows either an absent name or exactly one name with the stored UUID before
`state: present`. Power-cycle, start and autostart compare the name and UUID from
`vmware_guest_info` before their first mutation. Export retains partial results:
a mismatching successful response is converted into a failed per-VM result
before the callback. The callback independently rejects a stored UUID mismatch
before writing identity, MACs or state.

The full pipeline is the sole exception for an empty stored UUID after create.
Its create step has just proved the name absent and created the VM within the
same job; later steps may use that unbound object, and export then persists its
identity. Standalone power, export, start and autostart modes have no preceding
proof and require a stored UUID.

Production deployment support is direct standalone ESXi only. A vCenter
credential remains useful for the documented partial read-only inventory, but
is not a supported deploy target. The support-matrix guard pins that row,
including the first-datacenter and root-folder limits.

### Amendment: create binds identity per VM (see ADR-0041)

Create no longer runs one looped call over the whole selection. Each VM is one
unit that the worker drives, so the identity check and the binding both moved
inside that unit:

- The live check runs twice per unit, in `createVMPrepare` and again in
  `createVMLaunch` immediately before `state: present`, and its outcome is a
  closed fact (`vs_identity_conflict` with a code and a reason) reported as a
  `rejected` marker. A foreign namesake is therefore a decided outcome for that
  one VM, not an aborted call: as an unmarked abort it would have reached the
  worker as a protocol error and sent the operator to the wrong place, while a
  foreign namesake is the most common real case.
- After each success one transaction binds the identity: an empty UUID is bound,
  an equal UUID refreshes only the MOID, a differing UUID writes nothing, and a
  fourth evidence combination is `identity_result_invalid` rather than an
  interpretation. A create-only job therefore no longer needs a later export to
  learn who its VMs are.

`identity_unbound_allowed` stays exactly as decided above, including for `full`.
The plan that produced this amendment expected the per-VM binding to make it
unnecessary; it does not, and the reason is mechanical: `serverlist.yml` is
generated once when the job's artifacts are prepared, before the first playbook
runs. The UUID a later step of the same `full` job reads from that file is
therefore the state from before create, whatever the database now knows. Removing
the flag would require regenerating the artifact between steps, which is a
behavioural change with its own host proof and not a documentation edit.

### Amendment: replacement of an externally deleted VM and no unbound bypass (2026-09-27)

Decided by the operator on 2026-09-27 (IDR-P02 and IDR-R2 in
`docs/audits/2026-09-14-vm-identity-replacement-plan.md`). It supersedes two
statements of the amendment above.

- A differing stored UUID no longer always writes nothing. When the create
  preparation proves the stored UUID absent from a successfully read live
  inventory (neither the name nor the UUID is present) it records that UUID as
  `replaced_instance_uuid`; if the module then creates a new VM and exactly that
  UUID is still bound at commit time, the new instance replaces the binding in
  the same transaction. The report generation rotates and the imported MACs are
  forgotten, because both describe the deleted VM. MECM stays with the
  operator: delete the old device there, let the new MAC be imported, then run
  the MECM-ID reset. Create never deletes a VM; the operator's Create click on a
  VM whose instance they deleted is the authorization.
- A stored UUID that lives on under another name is refused before any
  mutation with `identity_bound_vm_renamed`, because a create would put a second
  instance next to it.
- `identity_unbound_allowed` is removed. A `full` job rewrites and re-uploads
  `serverlist.yml` after its create section, so power-cycle, export, start and
  autostart always require the bound UUID. This is the regeneration between
  steps the previous amendment named as the precondition; its ESXi lab proof
  remains an open acceptance item.

## Consequences

- Existing portal VMs remain unbound until a successful full export or explicit
  adoption. This is visible and fail-closed for standalone follow-up modes.
- A changed MOID with the same instance UUID is refreshed instead of treated as
  a collision.
- A foreign namesake can no longer be silently aligned by the normal create/full
  path, nor can its export overwrite portal lifecycle or MECM state.
- Adoption is an ownership decision, not a hardware reconciliation feature.
  Any later hardware-alignment action requires its own confirmation and design.
- vCenter inventory may inform an operator, but it does not expand the product's
  deploy topology.

## Verification

`VmIdentityCollisionTest`, `AnsibleVmIdentityContractTest`, the MAC callback wire
tests and the adoption Playwright scenario cover repository, live-playbook,
callback and browser boundaries. `check-doc-semantics.sh` plus its positive,
negative and zero-match harness cases prevents the vCenter matrix from drifting.


## Amendment (2026-10-05): adoption removed (WM-E2a)

The explicit **Adopt identity** action is withdrawn. It could replace an
existing binding to a different instance UUID without the guarantees of the
create replacement (IDR-P02), and nothing on a VM proves that VirtuSphere ever
created it. A namesake that is not bound now blocks until an operator renames
or deletes it on ESXi or deletes the portal VM; the block links the portal VM
and the inventory refresh. Unbound legacy VMs are not taken over. `adopt_vm`,
`repo_adopt_vm_identity()` and `repo_vm_identity_adopt_locked()` are gone; a
POST of the old action changes nothing. The audit event `vm.identity_adopted`
stays registered and labelled as a historical event so that old rows remain
readable. The consequence above about "explicit adoption" no longer applies:
an unbound portal VM is bound only by its own create. The adoption Playwright
scenario named under Verification became "identity conflict: links instead of
adoption" in `tests/e2e/specs/deploy-actions.spec.js`.

## Amendment (2026-12-02): one exception to "bound only by its own create" (AU5)

User decision of 01.12.2026. "An unbound portal VM is bound only by its own
create" gains exactly one exception: the operator release of an unresolved
create unit **of that very create** as existing, in its case `new`
(ADR-0041 amendment of 2026-12-02). It binds only when all of this holds,
decided again in the release transaction once mission, job, unit and VM are
locked. The search for another carrier of the UUID is a locking read
(`FOR SHARE`) and is repeated after the write; anything but exactly one carrier
rolls the release back. Without an index on the UUID column the locking read
share-locks every row of `deploy_vms` until the short release commits, so two
releases of case `new` in two missions, whatever their UUIDs, or a release and
another VM writer can deadlock; MySQL then aborts one side (1213), or the
waiting side runs into the lock wait timeout (1205), which any lock of the path
can cause. A release so aborted writes nothing, leaves one server log line and
is refused on the job log; any other database error keeps its unknown outcome
(AU15). The inventory is
read as the evidence of its pull, not locked:

- the portal VM carries no instance UUID and still has the unit's name;
- the job's own Prepare did not find the name right before the launch
  (`existed_before = 0`), and the launch is evidenced (async job id of the row
  or the durable launch intent of the VM journal);
- a successful inventory pull of the job's ESXi access, strictly newer than job
  and unit, lists exactly that name with a complete identity, and no other
  portal VM in any mission carries that UUID;
- the operator states, as a second required statement besides Recent Tasks,
  that this VM is the one the job created and exists once on the host.

The binding goes through the one writer `repo_deploy_vm_write_binding()`, the
same statement the success commit uses (K17 host and credential included), and
never rotates the report generation or forgets MACs. "Adopt identity" stays
removed: there is no adoption of VMs the portal did not try to create, no
choice among namesakes, and no replacement of an existing binding; a stored
UUID that differs from the inventory's, including an IDR-P02 replacement, is
refused. The cost of a false statement is a binding to a foreign VM that the
next run aligns while it is powered off; that is why every condition above is
evidence and only the origin is the operator's word. Verification:
`DeployCreateReleaseExistingTest`.
