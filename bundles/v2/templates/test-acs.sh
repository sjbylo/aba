#!/bin/bash -e
# test-acs.sh -- Advanced Cluster Security (RHACS) operator + Central operand

source "$(dirname "$0")/bundle-test-lib.sh"

NS=stackrox

echo_step "Checking operator rhacs-operator in package manifest"
oc get packagemanifests | grep rhacs-operator

# RHACS 5.0.2 rejects a new Central while the built-in edit or admin
# role can create centrals (RHSB-2026-022). OLMv0 adds that permission
# when it installs the operator, and it puts the label back if removed
# by hand. This is the switch OLM itself honors. Set it before the
# operator is installed. OpenShift 5.1 does this for new clusters.
# 5.0 and 4.y do not.
cat << 'EOF' | oc apply -f -
apiVersion: operators.coreos.com/v1
kind: OLMConfig
metadata:
  name: cluster
spec:
  features:
    roleAggregation:
      disable: true
EOF

cat << EOF | oc apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: $NS
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: rhacs-operator-group
  namespace: $NS
spec: {}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: rhacs-operator
  namespace: $NS
spec:
  name: rhacs-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
  installPlanApproval: Automatic
  config:
    env:
    - name: IGNORE_UNSAFE_RBAC
      value: "true"
EOF

# 4.22.25 drops roleAggregation from OLMConfig (the field arrives in
# 4.22.26). RHACS 5.0.2 then taints Central. This policy is the
# documented stand-in: a namespace editor cannot create Central.
cat << 'EOF' | oc apply -f -
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: rhacs-require-cluster-privileges
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
    - apiGroups: ["platform.stackrox.io"]
      apiVersions: ["*"]
      operations: ["CREATE", "UPDATE"]
      resources: ["centrals", "securedclusters"]
  variables:
  - name: canListAllSecrets
    expression: "authorizer.group('').resource('secrets').check('list').allowed()"
  - name: canUpdateAllDeployments
    expression: "authorizer.group('apps').resource('deployments').check('update').allowed()"
  validations:
  - expression: "variables.canListAllSecrets && variables.canUpdateAllDeployments"
    reason: Forbidden
    messageExpression: >-
      'Creating or updating a ' + request.kind.kind +
      ' requires cluster-wide permission to list secrets and update deployments.'
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: rhacs-require-cluster-privileges
spec:
  policyName: rhacs-require-cluster-privileges
  validationActions: [Deny, Audit]
EOF

wait_for_csv "rhacs-operator"

# The CSV can already be Succeeded while the deployment is still rolling
# out the env. Central created before that rollout is tainted again.
echo_step "Wait for the RHACS operator to receive IGNORE_UNSAFE_RBAC"
start_s=$(date +%s)
op_dep=
until [ -n "$op_dep" ]; do
	for name in $(oc get deploy -n "$NS" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'); do
		if oc get deploy "$name" -n "$NS" -o jsonpath='{range .spec.template.spec.containers[*].env[*]}{.name}={.value}{"\n"}{end}' | grep -qx 'IGNORE_UNSAFE_RBAC=true'; then
			op_dep=$name
			break
		fi
	done
	if [ -n "$op_dep" ]; then
		break
	fi
	sleep 5
	elapsed_s=$(( $(date +%s) - start_s ))
	if [ "$elapsed_s" -gt 600 ]; then
		echo "ERROR: RHACS operator did not receive IGNORE_UNSAFE_RBAC within 600s" >&2
		oc get deploy -n "$NS" -o yaml >&2
		exit 1
	fi
done
oc rollout status "deploy/$op_dep" -n "$NS" --timeout=600s

if oc get central stackrox-central-services -n "$NS" >/dev/null 2>&1; then
	tainted=$(oc get central stackrox-central-services -n "$NS" -o jsonpath='{.status.conditions[?(@.type=="Tainted")].status}')
	if [ "$tainted" = True ]; then
		echo_step "Delete tainted Central so it can be recreated"
		oc delete central stackrox-central-services -n "$NS" --wait=true
	fi
fi

result_out "ACS Operator installation test: ok"

echo_step "Install Central operand"

cat << EOF | oc apply -f -
apiVersion: platform.stackrox.io/v1alpha1
kind: Central
metadata:
  name: stackrox-central-services
  namespace: $NS
spec:
  central:
    exposure:
      route:
        enabled: true
    persistence:
      ephemeral: {}
EOF

wait_for_operand Central stackrox-central-services $NS \
	'{.status.conditions[?(@.type=="Deployed")].status}' '^True$' 600

wait_all_pods $NS

echo_step "Showing ACS pods"
echo
oc get po -n $NS
echo

result_out "ACS Central installation test: ok"
