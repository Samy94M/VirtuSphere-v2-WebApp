#!/bin/sh
# Compose healthcheck for FIXTURE_ROLE=dc (AU17). Proves that slapd answers
# LDAP without sending a Bind: the tests count completed binds on a
# controller (cn=Bind,cn=Operations,cn=Monitor) and require that nothing but
# their own probe binds in between. `ldapsearch -x` always sends an anonymous
# simple bind, and slapd counts it like any other bind; a healthcheck that
# binds every few seconds therefore made those counts depend on timing.
#
# LDAPv3 allows a search without a prior bind (anonymous). The request below
# is one hand-encoded LDAPMessage over loopback plaintext (ldap:///, never
# published outside the container network):
#   messageID 1, SearchRequest baseObject "" (RootDSE), scope base,
#   derefAliases never, no size/time limit, typesOnly false,
#   filter (objectClass=*), attributes [namingContexts]
# Healthy means the answer names this fixture's suffix, which only a slapd
# that has opened its database can return. The input stays open for one
# second after the request: at the end of its input socat half-closes the
# connection, and slapd then drops the answer (measured 03.12.2026). The
# answer itself arrives in milliseconds.
set -eu

{
    printf '\060\065\002\001\001\143\060\004\000\012\001\000\012\001\000\002\001\000\002\001\000\001\001\000\207\013objectClass\060\020\004\016namingContexts'
    sleep 1
} | socat -T 4 - TCP:127.0.0.1:389 | grep -qa 'dc=vs-ldap,dc=test'
