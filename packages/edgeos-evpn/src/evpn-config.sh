#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# evpn-config.sh -- parse and validate the complete `protocols evpn` subtree.
# No network mutation happens here.  The parsed values are the authoritative
# desired state for one instance.

CONFIG_ERRORS=()
declare -A NEIGHBOR_REMOTE_AS=()
declare -A NEIGHBOR_RR=()
declare -A NEIGHBOR_DESCRIPTION=()
declare -A VNI_MTU=()
declare -A VNI_RD=()
declare -A VNI_RT_IMPORT=()
declare -A VNI_RT_EXPORT=()
declare -A VNI_BRIDGE=()

evpn_config_error() {
    CONFIG_ERRORS+=("$*")
}

evpn_config_reset() {
    DESIRED_DESCRIPTION=
    DESIRED_DISABLED=0
    DESIRED_UNDERLAY=
    DESIRED_VTEP_TEXT=
    DESIRED_VTEP_ADDR=
    DESIRED_VTEP_LEN=
    DESIRED_GATEWAY=
    DESIRED_LOCAL_AS=
    DESIRED_ROUTER_ID=
    NEIGHBORS=()
    NEIGHBOR_REMOTE_AS=()
    NEIGHBOR_RR=()
    NEIGHBOR_DESCRIPTION=()
    VNIS=()
    VNI_MTU=()
    VNI_RD=()
    VNI_RT_IMPORT=()
    VNI_RT_EXPORT=()
    VNI_BRIDGE=()
    CONFIG_ERRORS=()
}

evpn_config_instance_count() {
    local list count
    list=$(evpn_cfg_children protocols evpn) || return $?
    count=$(printf '%s\n' "$list" | awk 'NF { n++ } END { print n + 0 }')
    printf '%s\n' "$count"
}

evpn_config_foreign_namespaces() {
    local list ns
    command -v "$EVPN_IP" >/dev/null 2>&1 || {
        evpn_config_error "iproute2 is not available"
        return 0
    }
    list=$("$EVPN_IP" netns list 2>/dev/null) || {
        evpn_config_error "cannot list network namespaces"
        return 0
    }
    for ns in $list; do
        case "$ns" in
            evpn[0-9]*)
                if [ "$ns" != "$EVPN_NS" ]; then
                    printf '%s\n' "$ns"
                fi
                ;;
        esac
    done
}

evpn_config_validate_text() {
    local what=$1 value=$2
    case "$value" in
        *$'\n'* | *$'\r'* | *$'\t'*)
            evpn_config_error "$what contains a control character"
            ;;
    esac
}

evpn_config_read() {
    local instance=$1 value list item n raw vni br mtu imports exports
    evpn_config_reset
    if ! evpn_cfg_exists protocols evpn "$instance"; then
        return 1
    fi

    DESIRED_DESCRIPTION=$(evpn_cfg_optional protocols evpn "$instance" description)
    evpn_config_validate_text description "$DESIRED_DESCRIPTION"
    if evpn_cfg_exists protocols evpn "$instance" disable; then
        DESIRED_DISABLED=1
    fi

    DESIRED_UNDERLAY=$(evpn_cfg_optional protocols evpn "$instance" vtep underlay-interface)
    DESIRED_VTEP_TEXT=$(evpn_cfg_optional protocols evpn "$instance" vtep local-address)
    DESIRED_GATEWAY=$(evpn_cfg_optional protocols evpn "$instance" vtep default-gateway)
    DESIRED_LOCAL_AS=$(evpn_cfg_optional protocols evpn "$instance" bgp local-as)
    DESIRED_ROUTER_ID=$(evpn_cfg_optional protocols evpn "$instance" bgp router-id)

    list=$(evpn_cfg_children_optional protocols evpn "$instance" bgp neighbor) || {
        rc=$?
        [ "$rc" -eq 2 ] && evpn_die "configuration API failure reading bgp neighbors"
        list=
    }
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        NEIGHBORS+=("$n")
        NEIGHBOR_REMOTE_AS["$n"]=$(evpn_cfg_optional protocols evpn "$instance" bgp neighbor "$n" remote-as)
        if evpn_cfg_exists protocols evpn "$instance" bgp neighbor "$n" route-reflector-client; then
            NEIGHBOR_RR["$n"]=1
        else
            NEIGHBOR_RR["$n"]=0
        fi
        NEIGHBOR_DESCRIPTION["$n"]=$(evpn_cfg_optional protocols evpn "$instance" bgp neighbor "$n" description)
        evpn_config_validate_text "neighbor $n description" "${NEIGHBOR_DESCRIPTION[$n]}"
    done <<<"$list"

    list=$(evpn_cfg_children_optional protocols evpn "$instance" vni) || {
        rc=$?
        [ "$rc" -eq 2 ] && evpn_die "configuration API failure reading VNIs"
        list=
    }
    while IFS= read -r vni; do
        [ -n "$vni" ] || continue
        VNIS+=("$vni")
        mtu=$(evpn_cfg_optional protocols evpn "$instance" vni "$vni" mtu)
        VNI_MTU["$vni"]=${mtu:-$EVPN_DEFAULT_MTU}
        VNI_RD["$vni"]=$(evpn_cfg_optional protocols evpn "$instance" vni "$vni" route-distinguisher)
        imports=$(evpn_cfg_values_optional protocols evpn "$instance" vni "$vni" route-target import) || {
            rc=$?
            [ "$rc" -eq 2 ] && evpn_die "configuration API failure reading route-target imports"
            imports=
        }
        exports=$(evpn_cfg_values_optional protocols evpn "$instance" vni "$vni" route-target export) || {
            rc=$?
            [ "$rc" -eq 2 ] && evpn_die "configuration API failure reading route-target exports"
            exports=
        }
        VNI_RT_IMPORT["$vni"]=$(printf '%s\n' "$imports" | awk 'NF' | sort -u | paste -sd ' ' -)
        VNI_RT_EXPORT["$vni"]=$(printf '%s\n' "$exports" | awk 'NF' | sort -u | paste -sd ' ' -)
        VNI_BRIDGE["$vni"]=$(evpn_cfg_optional protocols evpn "$instance" vni "$vni" tenant bridge)
    done <<<"$list"

    local count rc=0
    count=$(evpn_config_instance_count) || rc=$?
    if [ "$rc" -eq 2 ]; then
        evpn_die "configuration API failure reading protocols evpn"
    fi
    if [ "$rc" -eq 0 ] && [ "$count" -ne 1 ]; then
        evpn_config_error "v1 supports exactly one protocols evpn instance (found $count)"
    fi

    if [ "$DESIRED_DISABLED" = 1 ]; then
        # A disabled instance still has to be a complete, valid configuration:
        # re-enabling must not require a second schema validation pass.
        :
    fi

    if ! evpn_valid_asn "$DESIRED_LOCAL_AS"; then
        evpn_config_error "bgp local-as must be 1-4294967294"
    fi
    if ! evpn_valid_router_id "$DESIRED_ROUTER_ID"; then
        evpn_config_error "bgp router-id must be a non-zero dotted quad"
    fi

    if [ -z "$DESIRED_UNDERLAY" ]; then
        evpn_config_error "vtep underlay-interface is required"
    elif ! "$EVPN_ADDR" validate-ifname "$DESIRED_UNDERLAY" >/dev/null 2>&1; then
        evpn_config_error "vtep underlay-interface is not a safe interface name"
    fi

    if [ -z "$DESIRED_VTEP_TEXT" ]; then
        evpn_config_error "vtep local-address is required"
    elif value=$(evpn_validate_vtep "$DESIRED_VTEP_TEXT" 2>/dev/null); then
        DESIRED_VTEP_TEXT=$value
        evpn_split_prefix "$DESIRED_VTEP_TEXT" || {
            evpn_config_error "vtep local-address prefix is malformed"
            DESIRED_VTEP_ADDR=
            DESIRED_VTEP_LEN=
        }
        DESIRED_VTEP_ADDR=$EVPN_PREFIX_ADDR
        DESIRED_VTEP_LEN=$EVPN_PREFIX_LEN
        if [ -n "$DESIRED_VTEP_LEN" ] && [ "$DESIRED_VTEP_LEN" -eq 128 ]; then
            evpn_config_error "vtep local-address /128 requires an on-link route, which v1 does not configure"
        fi
    else
        evpn_config_error "vtep local-address must be a global IPv6 address with a prefix"
        DESIRED_VTEP_TEXT=
        DESIRED_VTEP_ADDR=
        DESIRED_VTEP_LEN=
    fi

    if [ -n "$DESIRED_GATEWAY" ]; then
        if value=$(evpn_validate_gateway "$DESIRED_GATEWAY" 2>/dev/null); then
            DESIRED_GATEWAY=$value
        else
            evpn_config_error "vtep default-gateway must be a global IPv6 address"
            DESIRED_GATEWAY=
        fi
    fi
    if [ -n "$DESIRED_GATEWAY" ] && [ -n "$DESIRED_VTEP_TEXT" ]; then
        if ! evpn_prefix_contains "$DESIRED_VTEP_TEXT" "$DESIRED_GATEWAY"; then
            evpn_config_error "vtep default-gateway is not on-link for $DESIRED_VTEP_TEXT"
        fi
    fi

    if [ "${#NEIGHBORS[@]}" -eq 0 ]; then
        evpn_config_error "at least one bgp neighbor is required"
    fi
    local -A seen_neighbors=()
    for n in "${NEIGHBORS[@]}"; do
        raw=$n
        if value=$(evpn_validate_neighbor "$raw" 2>/dev/null); then
            n=$value
        else
            evpn_config_error "bgp neighbor '$raw' must be a global IPv6 address"
            continue
        fi
        if [ -n "${seen_neighbors[$n]:-}" ]; then
            evpn_config_error "duplicate bgp neighbor $n"
            continue
        fi
        seen_neighbors["$n"]=1
        if [ -n "$DESIRED_VTEP_ADDR" ] && [ "$n" = "$DESIRED_VTEP_ADDR" ]; then
            evpn_config_error "bgp neighbor $n is the local VTEP address"
        fi
        if ! evpn_valid_asn "${NEIGHBOR_REMOTE_AS[$raw]:-}"; then
            evpn_config_error "bgp neighbor $n remote-as must be 1-4294967294"
        fi
    done

    # Re-index the neighbor arrays with canonical addresses.
    local -a canonical_neighbors=()
    local -A canonical_as=() canonical_rr=() canonical_desc=()
    for n in "${!NEIGHBOR_REMOTE_AS[@]}"; do
        if value=$(evpn_validate_neighbor "$n" 2>/dev/null); then
            canonical_neighbors+=("$value")
            canonical_as["$value"]=${NEIGHBOR_REMOTE_AS[$n]}
            canonical_rr["$value"]=${NEIGHBOR_RR[$n]:-0}
            canonical_desc["$value"]=${NEIGHBOR_DESCRIPTION[$n]:-}
        fi
    done
    NEIGHBORS=("${canonical_neighbors[@]}")
    NEIGHBOR_REMOTE_AS=()
    NEIGHBOR_RR=()
    NEIGHBOR_DESCRIPTION=()
    for n in "${NEIGHBORS[@]}"; do
        NEIGHBOR_REMOTE_AS["$n"]=${canonical_as[$n]}
        NEIGHBOR_RR["$n"]=${canonical_rr[$n]:-0}
        NEIGHBOR_DESCRIPTION["$n"]=${canonical_desc[$n]:-}
    done

    if [ "${#VNIS[@]}" -eq 0 ]; then
        evpn_config_error "at least one vni is required"
    fi
    local -A seen_vnis=() seen_rds=() seen_bridges=()
    for vni in "${VNIS[@]}"; do
        if ! evpn_valid_vni "$vni"; then
            evpn_config_error "vni '$vni' must be 1-16777215"
            continue
        fi
        if [ -n "${seen_vnis[$vni]:-}" ]; then
            evpn_config_error "duplicate vni $vni"
            continue
        fi
        seen_vnis["$vni"]=1
        if ! evpn_valid_mtu "${VNI_MTU[$vni]}"; then
            evpn_config_error "vni $vni mtu must be 1280-8024"
        fi
        if ! evpn_valid_rd_rt "${VNI_RD[$vni]}"; then
            evpn_config_error "vni $vni route-distinguisher is invalid"
        elif [ -n "${seen_rds[${VNI_RD[$vni]}]:-}" ]; then
            evpn_config_error "vni $vni route-distinguisher is not unique"
        else
            seen_rds["${VNI_RD[$vni]}"]=1
        fi
        if [ -z "${VNI_RT_IMPORT[$vni]}" ]; then
            evpn_config_error "vni $vni requires at least one route-target import"
        else
            for item in ${VNI_RT_IMPORT[$vni]}; do
                evpn_valid_rd_rt "$item" ||
                    evpn_config_error "vni $vni route-target import '$item' is invalid"
            done
        fi
        if [ -z "${VNI_RT_EXPORT[$vni]}" ]; then
            evpn_config_error "vni $vni requires at least one route-target export"
        else
            for item in ${VNI_RT_EXPORT[$vni]}; do
                evpn_valid_rd_rt "$item" ||
                    evpn_config_error "vni $vni route-target export '$item' is invalid"
            done
        fi
        br=${VNI_BRIDGE[$vni]}
        if ! evpn_valid_bridge "$br"; then
            evpn_config_error "vni $vni tenant bridge must be named brN"
            continue
        fi
        if [ -n "${seen_bridges[$br]:-}" ]; then
            evpn_config_error "tenant bridge $br is attached to more than one VNI"
        fi
        seen_bridges["$br"]=1
        if [ -n "$DESIRED_UNDERLAY" ] && [ "$br" = "$DESIRED_UNDERLAY" ]; then
            evpn_config_error "tenant bridge $br is the underlay interface"
        fi
        if ! evpn_cfg_exists interfaces bridge "$br"; then
            evpn_config_error "tenant bridge $br does not exist under interfaces bridge"
            continue
        fi
        local bridge_mtu
        bridge_mtu=$(evpn_cfg_optional interfaces bridge "$br" mtu)
        bridge_mtu=${bridge_mtu:-1500}
        case "$bridge_mtu" in
            '' | *[!0-9]*)
                evpn_config_error "tenant bridge $br mtu is invalid"
                ;;
            *)
                if [ "$bridge_mtu" -gt "${VNI_MTU[$vni]}" ]; then
                    evpn_config_error \
                        "tenant bridge $br mtu $bridge_mtu exceeds vni $vni mtu ${VNI_MTU[$vni]}"
                fi
                ;;
        esac
    done

    if ! evpn_derived_names_valid; then
        evpn_config_error "a derived namespace or interface name exceeds the 15-byte Linux limit"
    fi

    local foreign
    foreign=$(evpn_config_foreign_namespaces)
    if [ -n "$foreign" ]; then
        evpn_config_error "another EVPN namespace exists ($foreign); v1 supports one instance"
    fi

    if [ -n "$DESIRED_VTEP_TEXT" ] && evpn_addr_present_default "$DESIRED_VTEP_TEXT"; then
        evpn_config_error "vtep local-address $DESIRED_VTEP_TEXT is already owned in the default namespace"
    fi

    if [ -n "$DESIRED_UNDERLAY" ]; then
        local kind master parent_mtu
        kind=$(evpn_link_kind "$DESIRED_UNDERLAY" 2>/dev/null || true)
        if [ -z "$kind" ]; then
            if ! evpn_link_exists "$DESIRED_UNDERLAY"; then
                evpn_config_error "vtep underlay-interface $DESIRED_UNDERLAY does not exist"
            fi
        else
            case "$kind" in
                vlan) ;;
                *)
                    evpn_config_error \
                        "vtep underlay-interface $DESIRED_UNDERLAY has unsupported kind '$kind'"
                    ;;
            esac
        fi
        master=$(evpn_link_master "$DESIRED_UNDERLAY" 2>/dev/null || true)
        if [ -n "$master" ]; then
            evpn_config_error \
                "vtep underlay-interface $DESIRED_UNDERLAY is enslaved to bridge $master"
        fi
        parent_mtu=$(evpn_link_mtu "$DESIRED_UNDERLAY" 2>/dev/null || true)
        if [ -z "$parent_mtu" ]; then
            evpn_config_error "cannot determine the MTU of underlay interface $DESIRED_UNDERLAY"
        else
            for vni in "${VNIS[@]}"; do
                [ -n "${VNI_MTU[$vni]:-}" ] || continue
                if [ "${VNI_MTU[$vni]}" -gt 0 ] &&
                    [ $((VNI_MTU[$vni] + 70)) -gt "$parent_mtu" ]; then
                    evpn_config_error \
                        "vni $vni mtu ${VNI_MTU[$vni]} plus VXLAN/IPv6 overhead exceeds underlay MTU $parent_mtu"
                fi
            done
        fi
    fi

    if ! evpn_platform_mtu; then
        evpn_config_error "cannot determine the platform MTU"
    elif [ "${#VNIS[@]}" -gt 0 ] && [ -n "${VNI_MTU[${VNIS[0]}]:-}" ]; then
        for vni in "${VNIS[@]}"; do
            [ -n "${VNI_MTU[$vni]:-}" ] || continue
            if evpn_valid_mtu "${VNI_MTU[$vni]}" &&
                [ "${VNI_MTU[$vni]}" -gt "$EVPN_PLATFORM_MTU" ]; then
                evpn_config_error \
                    "vni $vni mtu ${VNI_MTU[$vni]} exceeds platform MTU $EVPN_PLATFORM_MTU"
            fi
        done
    fi

    if [ "${#CONFIG_ERRORS[@]}" -gt 0 ]; then
        return 1
    fi
    return 0
}

# Write the canonical desired state and compute its generation.  This is the
# only function that publishes the parsed state; it is called after validation
# and before any network mutation.
evpn_config_write_desired() {
    local vni n
    local -a sorted_vnis sorted_neighbors
    evpn_secure_dir "$EVPN_INSTANCE_DIR" 0750 || evpn_die "cannot create state directory"
    {
        printf 'schema=%s\n' "$EVPN_SCHEMA"
        printf 'instance=%s\n' "$EVPN_INSTANCE"
        printf 'description=%s\n' "$DESIRED_DESCRIPTION"
        printf 'disabled=%s\n' "$DESIRED_DISABLED"
        printf 'vtep.underlay=%s\n' "$DESIRED_UNDERLAY"
        printf 'vtep.local=%s\n' "$DESIRED_VTEP_TEXT"
        printf 'vtep.gateway=%s\n' "$DESIRED_GATEWAY"
        printf 'bgp.local-as=%s\n' "$DESIRED_LOCAL_AS"
        printf 'bgp.router-id=%s\n' "$DESIRED_ROUTER_ID"
        mapfile -t sorted_neighbors < <(printf '%s\n' "${NEIGHBORS[@]}" | awk 'NF' | sort)
        for n in "${sorted_neighbors[@]}"; do
            printf 'neighbor.%s.remote-as=%s\n' "$n" "${NEIGHBOR_REMOTE_AS[$n]}"
            printf 'neighbor.%s.rr-client=%s\n' "$n" "${NEIGHBOR_RR[$n]:-0}"
            printf 'neighbor.%s.description=%s\n' "$n" "${NEIGHBOR_DESCRIPTION[$n]:-}"
        done
        mapfile -t sorted_vnis < <(printf '%s\n' "${VNIS[@]}" | awk 'NF' | sort -n)
        for vni in "${sorted_vnis[@]}"; do
            printf 'vni.%s.mtu=%s\n' "$vni" "${VNI_MTU[$vni]}"
            printf 'vni.%s.rd=%s\n' "$vni" "${VNI_RD[$vni]}"
            printf 'vni.%s.rt-import=%s\n' "$vni" "${VNI_RT_IMPORT[$vni]}"
            printf 'vni.%s.rt-export=%s\n' "$vni" "${VNI_RT_EXPORT[$vni]}"
            printf 'vni.%s.tenant.bridge=%s\n' "$vni" "${VNI_BRIDGE[$vni]}"
        done
    } >"$EVPN_DESIRED_FILE.tmp" || evpn_die "cannot write desired state"
    evpn_secure_file "$EVPN_DESIRED_FILE.tmp" 0640 || evpn_die "cannot secure desired state"
    sync "$EVPN_DESIRED_FILE.tmp" 2>/dev/null || sync
    mv -f "$EVPN_DESIRED_FILE.tmp" "$EVPN_DESIRED_FILE" ||
        evpn_die "cannot publish desired state"
    evpn_compute_generation
}

evpn_config_print_errors() {
    local e
    for e in "${CONFIG_ERRORS[@]}"; do
        printf 'edgeos-evpn: ERROR: %s\n' "$e" >&2
    done
}

# Parse, validate and publish desired state.  Returns 1 (with diagnostics) for
# invalid configuration; the caller must not mutate anything in that case.
evpn_config_load() {
    local instance=$1
    if ! evpn_config_read "$instance"; then
        if [ "${#CONFIG_ERRORS[@]}" -eq 0 ]; then
            return 1
        fi
        evpn_config_print_errors
        return 1
    fi
    evpn_config_write_desired
    return 0
}
