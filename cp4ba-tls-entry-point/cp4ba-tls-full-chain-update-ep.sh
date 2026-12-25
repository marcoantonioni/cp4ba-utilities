#!/bin/bash

#set -euo pipefail


_CLR_RED="\033[0;31m"   #'0;31' is Red's ANSI color code
_CLR_GREEN="\033[0;32m"   #'0;32' is Green's ANSI color code
_CLR_YELLOW="\033[1;33m"   #'1;32' is Yellow's ANSI color code
_CLR_BLUE="\033[0;34m"   #'0;34' is Blue's ANSI color code
_CLR_NC="\033[0m"

_ECHO=0
_TARGET_NAMESPACE=""
_TARGET_ZEN_SERVICE_NAME="${CP4BA_INST_ZS_NAME:-iaf-zen-cpdservice}"
_TARGET_NEW_SECRET_NAME="${CP4BA_INST_ZS_TARGET_SECRET:-my-letsencrypt}"
_SOURCE_SECRET_NAME=""
_SOURCE_SECRET_NAMESPACE=""
_TMP_CERT_FOLDER=""
_DEFAULT_CERT_NAME=""


#----------------------------------------------------
_SCRIPT_PATH="${BASH_SOURCE}"
while [ -L "${_SCRIPT_PATH}" ]; do
  _SCRIPT_DIR="$(cd -P "$(dirname "${_SCRIPT_PATH}")" >/dev/null 2>&1 && pwd)"
  _SCRIPT_PATH="$(readlink "${_SCRIPT_PATH}")"
  [[ ${_SCRIPT_PATH} != /* ]] && _SCRIPT_PATH="${_SCRIPT_DIR}/${_SCRIPT_PATH}"
done
_SCRIPT_PATH="$(readlink -f "${_SCRIPT_PATH}")"
_SCRIPT_DIR="$(cd -P "$(dirname -- "${_SCRIPT_PATH}")" >/dev/null 2>&1 && pwd)"

#----------------------------------------------------
if [[ ! -f "$_SCRIPT_DIR/../../cp4ba-logger/scripts/logger.sh" ]]; then
  echo "Error, log package not found !"
  echo "Clone it alongside with other cp4ba-..."
  echo "use the command: git clone https://github.com/marcoantonioni/cp4ba-logger"
  exit 1
fi
source $_SCRIPT_DIR/../../cp4ba-logger/scripts/logger.sh
if [[ -z "${CP4BA_LOGGING_ENABLED}" ]]; then 
  export CP4BA_LOGGING_ENABLED=true
fi
if [[ -z "${CP4BA_LOG_LEVEL}" ]]; then 
  export CP4BA_LOG_LEVEL="INFO"
fi
if [[ -z "${CP4BA_LOG_TO_CONSOLE}" ]]; then 
  export CP4BA_LOG_TO_CONSOLE=true
fi
if [[ -z "${CP4BA_LOG_TO_FILE}" ]]; then 
  export CP4BA_LOG_TO_FILE=false
fi
if [[ -z "${CP4BA_LOG_FILE}" ]]; then 
  export CP4BA_LOG_FILE=""
fi
if [[ -z "${CP4BA_LOG_MAX_SIZE}" ]]; then 
  export CP4BA_LOG_MAX_SIZE=$((10 * 1024 * 1024))
fi
if [[ -z "${CP4BA_LOG_BACKUP_COUNT}" ]]; then 
  export CP4BA_LOG_BACKUP_COUNT=5
fi

#--------------------------------------------------------
_INST_TMP_FOLDER="/tmp"
setTemporaryFolder () {
  _OK=0
  _ERR_MSG_FOLDER="is a folder"
  _ERR_MSG_PERMISSIONS=""
  if [[ ! -z "${CP4BA_INST_TMP_FOLDER}" ]]; then
    if [[ -d "${CP4BA_INST_TMP_FOLDER}" ]]; then
      if [[ -r "${CP4BA_INST_TMP_FOLDER}" ]] && [[ -w "${CP4BA_INST_TMP_FOLDER}" ]]; then 
        _OK=1
      else
        _ERR_MSG_PERMISSIONS=", you have not rights to read and/or write"
        _OK=-1
      fi
    else
      _ERR_MSG_FOLDER="is NOT a folder"
    fi

    if [[ $_OK -lt 1 ]]; then
      log_error "${_CLR_RED}[✗] ERROR '${_CLR_YELLOW}${CP4BA_INST_TMP_FOLDER}${_CLR_RED}' is not a valid temporary folder, check if it is a folder or if you have write permissions !${_CLR_NC}"
      log_error "${_CLR_RED}'${_CLR_YELLOW}${CP4BA_INST_TMP_FOLDER}${_CLR_RED}' ${_ERR_MSG_FOLDER}${_ERR_MSG_PERMISSIONS}${_CLR_NC}"
      exit 1
    fi
    export _INST_TMP_FOLDER="${CP4BA_INST_TMP_FOLDER}"
  fi
  log_info "${_CLR_GREEN}Running with temporary folder '${_CLR_YELLOW}${_INST_TMP_FOLDER}${_CLR_GREEN}'${_CLR_NC}"

}

usage () {
  echo ""
  echo -e "${_CLR_GREEN}usage: $_me
    -n target-namespace
    -z target-zenservice-name
    -s target-new-secret-name 
    -f source-secret-name
    -k source-secret-namespace
    -x no-wait-after-update
    -w wait-progress
    -u force-update
    ${_CLR_NC}"
}

_OK_PARAMS=0
_SOURCE_SECRET=0
_EXIST_SOURCE_SECRET=0
_EXIST_TARGET_SECRET=0
_EXIST_TARGET_ZEN_SERVICE=0
_WAIT_PROGRESS=false
_NO_WAIT_PROGRESS=false
_FORCE_UPDATE=false
_USE_WORKAROUND=false

#--------------------------------------------------------
# read command line params
while getopts n:z:s:f:k:wxur flag
do
    case "${flag}" in
        n) _TARGET_NAMESPACE=${OPTARG};;
        z) _TARGET_ZEN_SERVICE_NAME=${OPTARG};;
        s) _TARGET_NEW_SECRET_NAME=${OPTARG};;
        f) _SOURCE_SECRET_NAME=${OPTARG};;
        k) _SOURCE_SECRET_NAMESPACE=${OPTARG};;
        w) _WAIT_PROGRESS=true;;
        x) _NO_WAIT_PROGRESS=true;;
        u) _FORCE_UPDATE=true;;
        r) _USE_WORKAROUND=true;;
    esac
done


# ---------------------------------------------------------------------------
getIngressCertificateName() {
    local ingress_json
    ingress_json=$(oc get ingresscontroller default -n openshift-ingress-operator -o json 2>/dev/null)
    if [[ $? -gt 0 ]]; then
      log_error "Cannot read IngressController/default in namespace 'openshift-ingress-operator'"
      exit 1
    fi
    _DEFAULT_CERT_NAME=$(echo "${ingress_json}" | jq -r '.spec.defaultCertificate.name // "router-certs-default"')
    log_info "Default certificate secret name '${_CLR_YELLOW}${_DEFAULT_CERT_NAME}${_CLR_GREEN}'"
}

# ---------------------------------------------------------------------------
retrieveTlsCertAndKey() {

  local secret_json
  secret_json=$(oc get secret "${_DEFAULT_CERT_NAME}" -n openshift-ingress -o json 2>/dev/null)
  if [[ $? -gt 0 ]]; then
    log_error "Cannot read secret '${_CLR_YELLOW}${_DEFAULT_CERT_NAME}${_CLR_GREEN}' in namespace 'openshift-ingress'"
    exit 1
  fi
  local encoded_cert
  encoded_cert=$(echo "${secret_json}" | jq -r '.data["tls.crt"]')
  TLS_KEY_B64=$(echo "${secret_json}"  | jq -r '.data["tls.key"]')

  if [[ -z "${encoded_cert}" || "${encoded_cert}" == "null" ]]; then
    log_error "tls.crt not found in secret"
    exit 1
  fi
  if [[ -z "${TLS_KEY_B64}" || "${TLS_KEY_B64}" == "null" ]]; then
    log_error "tls.key not found in secret"
    exit 1
  fi
  echo $TLS_KEY_B64 | base64 -d | tr -d '\r' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/^$/d' > ${_TMP_CERT_FOLDER}/key.pem
#cat ${_TMP_CERT_FOLDER}/key.pem | tr -d '\r' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/^$/d' > ${_TMP_CERT_FOLDER}/key2.pem

  # Decode to PEM and write chain file
  echo "${encoded_cert}" | base64 -d | tr -d '\r' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/^$/d' > "${_TMP_CERT_FOLDER}/chain.pem"
#cat ${_TMP_CERT_FOLDER}/chain.pem | tr -d '\r' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/^$/d' > ${_TMP_CERT_FOLDER}/chain2.pem

  log_info "Chain written to '${_CLR_YELLOW}${_TMP_CERT_FOLDER}/chain.pem${_CLR_GREEN}'"

  # Validate it contains at least one certificate
  local cert_count
  cert_count=$(grep -c "BEGIN CERTIFICATE" "${_TMP_CERT_FOLDER}/chain.pem" || true)
  if [[ ${cert_count} -lt 1 ]]; then
    log_error "No PEM certificates found in decoded tls.crt"
    exit 1
  fi
  log_info "Certificate blocks in chain.pem '${_CLR_YELLOW}${cert_count}${_CLR_GREEN}'"

  # Re-encode only the certificate blocks (strips any non-PEM noise, normalises line endings)
  # Equivalent to Ansible's regex_findall + join + b64encode
  local clean_pem
  clean_pem=$(awk '/-----BEGIN CERTIFICATE-----/{found=1} found{print} /-----END CERTIFICATE-----/{found=0}' "${_TMP_CERT_FOLDER}/chain.pem")
  TLS_CRT_B64=$(printf '%s\r\n' "${clean_pem}" | base64 | tr -d '\n')

  # Split each certificate block into its own indexed file for chain-walking.
  # retrieve_ca_bundle reads chain-N.pem to walk from the last server cert upward
  # through the system bundle, collecting ALL missing intermediates + root CA.
  local idx=0
  local in_cert=false
  local cert_buf=""
  while IFS= read -r line; do
    if [[ "${line}" == *"BEGIN CERTIFICATE"* ]]; then
      in_cert=true
      cert_buf="${line}"$'\n'
    elif [[ "${line}" == *"END CERTIFICATE"* ]]; then
      cert_buf+="${line}"$'\n'
      (( idx++ )) || true
      printf '%s' "${cert_buf}" > "${_TMP_CERT_FOLDER}/chain-${idx}.pem"
      in_cert=false
      cert_buf=""
    elif [[ "${in_cert}" == "true" ]]; then
      cert_buf+="${line}"$'\n'
    fi
  done < "${_TMP_CERT_FOLDER}/chain.pem"

  # log "Split ${idx} certificate(s) into ${_TMP_CERT_FOLDER}/chain-N.pem files"
  # log "tls.crt re-encoded (base64, ${#TLS_CRT_B64} chars)"
  # log "tls.key retrieved  (base64, ${#TLS_KEY_B64} chars)"
}

# ---------------------------------------------------------------------------
retrieveCABundle() {
  local proxy_json
  proxy_json=$(oc get proxy cluster -o json 2>/dev/null)
  if [[ $? -gt 0 ]]; then 
    log_error "Cannot read Proxy/cluster"
    exit 1
  fi
  local trusted_ca_name
  trusted_ca_name=$(echo "${proxy_json}" | jq -r '.spec.trustedCA.name // ""')
  #log "Proxy trustedCA name: '${trusted_ca_name}'"

  # ---- Path A: proxy defines a user CA ConfigMap (unchanged) ----
  if [[ -n "${trusted_ca_name}" ]]; then
    log_info "Path A: fetching user-defined trusted CA from ConfigMap '${trusted_ca_name}'"

    local cm_json
    cm_json=$(oc get configmap "${trusted_ca_name}" -n openshift-config -o json 2>/dev/null)
    if [[ $? -gt 0 ]]; then
      log_error "Cannot read ConfigMap '${trusted_ca_name}' in openshift-config"
      exit 1
    fi

    local ca_bundle
    ca_bundle=$(echo "${cm_json}" | jq -r '.data["ca-bundle.crt"] // ""')
    if [[ -z "${ca_bundle}" ]]; then
      log_error "ca-bundle.crt key missing in ConfigMap '${trusted_ca_name}'"
      exit 1
    fi
    local combined
    combined=$(cat "${_TMP_CERT_FOLDER}/chain.pem"; printf '\r\n'; printf '%s' "${ca_bundle}")
    CA_CRT_B64=$(printf '%s\r\n' "${combined}" | base64 | tr -d '\n')

    combined=$(cat "${_TMP_CERT_FOLDER}/chain.pem"; printf '%s' "${ca_bundle}" | tr -d '\r' )
    echo "${combined}" | tr -d '\r' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/^$/d' > "${_TMP_CERT_FOLDER}/ca-bundle.crt"

    log_info "CA bundle built from user-defined proxy CA (Path A)"
    return
  fi

  # ---- Path B: walk the full issuer chain through the system bundle ----
  log_info "Path B: no proxy-defined CA, walking full issuer chain through system bundle"

  # Helper: extract issuer CN from a single-cert PEM file
  _get_issuer_cn() {
    openssl x509 -in "$1" -noout -issuer 2>/dev/null \
        | sed 's/.*[Cc][Nn]\s*=\s*//' \
        | sed 's/[,\/].*//' \
        | tr -d '\r' \
        | sed 's/^[[:space:]]*//' \
        | sed 's/[[:space:]]*$//'
  }

  # Helper: extract subject CN from a single-cert PEM file
  _get_subject_cn() {
    openssl x509 -in "$1" -noout -subject 2>/dev/null \
        | sed 's/.*[Cc][Nn]\s*=\s*//' \
        | sed 's/[,\/].*//' \
        | tr -d '\r' \
        | sed 's/^[[:space:]]*//' \
        | sed 's/[[:space:]]*$//'
  }

  # Helper: true if cert is self-signed (subject DN == issuer DN)
  _is_self_signed() {
    local subj iss
    subj=$(openssl x509 -in "$1" -noout -subject 2>/dev/null | sed 's/subject=//')
    iss=$(openssl  x509 -in "$1" -noout -issuer  2>/dev/null | sed 's/issuer=//')
    [[ "${subj}" == "${iss}" ]]
  }

  # Helper: extract PEM block from the system bundle whose comment label == CN
  # Bundle format:  "# <CA NAME>\n-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----"
  _extract_pem_by_cn_label() {
    local bundle_file="$1" cn_label="$2"
    awk -v cn="${cn_label}" '
        /^# / {
            label = substr($0, 3)
            sub(/[[:space:]]+$/, "", label)
            in_target = (label == cn) ? 1 : 0
            next
        }
        in_target && /-----BEGIN CERTIFICATE-----/ { collecting = 1 }
        collecting { block = block $0 "\n" }
        in_target && /-----END CERTIFICATE-----/ {
            if (collecting) { collecting = 0; found = block; block = "" }
        }
        END { printf "%s", found }
    ' "${bundle_file}"
  }

  # Fetch operator-controller-trusted-ca-bundle ConfigMap
  local sys_cm_json
  sys_cm_json=$(oc get configmap operator-controller-trusted-ca-bundle -n openshift-operator-controller -o json 2>/dev/null)
  if [[ $? -gt 0 ]]; then
    log_warning "Cannot read operator-controller-trusted-ca-bundle, falling back to tls.crt"
    sys_cm_json=""
  fi

  if [[ -z "${sys_cm_json}" ]]; then
    log_warning "No system bundle available, falling back to raw tls.crt as ca.crt"
    CA_CRT_B64=$(oc get secret "${DEFAULT_CERT_NAME}" -n openshift-ingress -o jsonpath='{.data.tls\.crt}')
    return
  fi

  local sys_bundle
  sys_bundle=$(echo "${sys_cm_json}" | jq -r '.data["ca-bundle.crt"] // ""')
  echo "${sys_bundle}" > "${_TMP_CERT_FOLDER}/sys-ca-bundle.crt"

  # Determine the last (topmost) cert in the chain sent by the ingress server.
  # Its ISSUER is the first CN we look for in the system bundle.
  local last_idx
  last_idx=$(ls "${_TMP_CERT_FOLDER}"/chain-*.pem 2>/dev/null | sed 's/.*chain-\([0-9]*\)\.pem/\1/' | sort -n | tail -1)

  if [[ -z "${last_idx}" ]]; then
    log_warning "No split chain files found, falling back to raw tls.crt as ca.crt"
    CA_CRT_B64=$(oc get secret "${DEFAULT_CERT_NAME}" -n openshift-ingress -o jsonpath='{.data.tls\.crt}')
    return
  fi

  # Chain-walk loop:
  # Starting from the last cert the server sends, iteratively find each issuer
  # in the system bundle until we reach a self-signed Root CA.
  # This collects ALL intermediate + root certs missing from the server chain.
  # Example for a Let's Encrypt 4-level chain:
  #   chain-2.pem (Intermediate 1: YR2)  → issuer = "Root YR"
  #     → walk step 1: find "Root YR" in bundle  → Cert 3 (Intermediate 2)
  #     → walk step 2: find "ISRG Root X1" in bundle → Cert 4 (Root CA, self-signed → stop)

  local current_pem="${_TMP_CERT_FOLDER}/chain-${last_idx}.pem"
  local extra_certs_pem=""
  local walk_step=0
  local max_walk=10

  while [[ ${walk_step} -lt ${max_walk} ]]; do
    (( walk_step++ )) || true

    # If the current cert is already self-signed, the chain is complete.
    if _is_self_signed "${current_pem}"; then
        break
    fi

    # Find the issuer CN of the current cert.
    local issuer_cn
    issuer_cn=$(_get_issuer_cn "${current_pem}")

    # Extract the matching PEM block from the system bundle.
    local found_pem
    found_pem=$(_extract_pem_by_cn_label "${_TMP_CERT_FOLDER}/sys-ca-bundle.crt" "${issuer_cn}")

    if [[ -z "${found_pem}" ]]; then
        log_warning "Issuer CN='${issuer_cn}' not found in system bundle, stopping walk"
        break
    fi

    # Save to temp file so we can inspect subject/issuer in the next iteration.
    local tmp_cert="${_TMP_CERT_FOLDER}/walk-${walk_step}.pem"
    printf '%s' "${found_pem}" > "${tmp_cert}"
    log_info "Found: subject=$(_get_subject_cn "${tmp_cert}")"

    # Accumulate this cert into the extra-certs string.
    extra_certs_pem+="${found_pem}"$'\r\n'

    # Advance: check whether this newly found cert is self-signed (= root).
    current_pem="${tmp_cert}"
  done

  if [[ -z "${extra_certs_pem}" ]]; then
    log_warning "Chain walk produced no extra CA certs, falling back to raw tls.crt as ca.crt"
    CA_CRT_B64=$(oc get secret "${DEFAULT_CERT_NAME}" -n openshift-ingress -o jsonpath='{.data.tls\.crt}')
    return
  fi

  log_info "Chain walk collected ${walk_step} extra CA cert(s) from system bundle"

  # Final ca.crt = chain.pem (server certs) + ALL walked CA certs
  # Produces the full 4-level structure:
  #   chain.pem    : Cert 1 (leaf) + Cert 2 (Intermediate 1 - from ingress secret)
  #   extra_certs  : Cert 3 (Intermediate 2 - from system bundle, walk step 1)
  #                + Cert 4 (Root CA         - from system bundle, walk step 2)
  local combined

  combined=$(cat "${_TMP_CERT_FOLDER}/chain.pem"; printf '%s' "${extra_certs_pem}")
  echo "${combined}" | tr -d '\r' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/^$/d' > "${_TMP_CERT_FOLDER}/ca-bundle.crt"

  CA_CRT_B64=$(printf '%s\r\n' "${combined}" | base64 | tr -d '\n')
  log_info "CA bundle built via full chain-walk (Path B), 4-level structure confirmed"
}


# ---------------------------------------------------------------------------
verifyChainWithOpenssl() {
  _KO=0
  local leaf_cert="${_TMP_CERT_FOLDER}/chain-1.pem"
  local ca_bundle="${_TMP_CERT_FOLDER}/ca-bundle.crt"

  if [[ ! -f "${leaf_cert}" ]]; then
    log_error "Leaf cert not found '${leaf_cert}'"
    exit 1
  fi  
  if [[ ! -f "${ca_bundle}" ]]; then
    log_error "CA bundle not found '${ca_bundle}'"
    exit 1
  fi
  # Count how many certs are in the final bundle
  local total_certs
  total_certs=$(grep -c "BEGIN CERTIFICATE" "${ca_bundle}" || true)
  log_info "Total certificate blocks in ca-bundle.crt '${_CLR_YELLOW}${total_certs}${_CLR_GREEN}'"

  if [[ "${total_certs}" -lt 4 ]]; then
    log_error "Expected at least 4 certificate blocks (leaf + 2 intermediates + root), found '${total_certs}'"
    _KO=1
  fi

  # Print subject/issuer chain for visibility
  log_info "Certificate chain (issuer → subject):"
  local san_list=""
  local expirationDate""
  local idx=0
  while IFS= read -r line; do
    if [[ "${line}" == *"BEGIN CERTIFICATE"* ]]; then
      cert_buf="${line}"$'\n'
    elif [[ "${line}" == *"END CERTIFICATE"* ]]; then
      cert_buf+="${line}"$'\n'
      (( idx++ )) || true
      local tmp="${_TMP_CERT_FOLDER}/verify-${idx}.pem"
      printf '%s' "${cert_buf}" > "${tmp}"

      if [[ $idx -eq 1 ]]; then
        san_list=$(openssl x509 -text -noout -in "${tmp}" | grep "DNS:" | sed 's/^[ \t]*//g')
        expirationDate=$(openssl x509 -noout -enddate -in "${tmp}")
      fi

      local subj iss
      subj=$(openssl x509 -in "${tmp}" -noout -subject 2>/dev/null \
          | sed 's/subject=//' | sed 's/^[[:space:]]*//')
      iss=$(openssl  x509 -in "${tmp}" -noout -issuer  2>/dev/null \
          | sed 's/issuer=//'  | sed 's/^[[:space:]]*//')
      if [[ "$iss" = "$subj" ]]; then
        iss="----"
      fi
      log_info "  Cert ${idx}: ${_CLR_YELLOW}${subj}${_CLR_GREEN}"
      log_info "          ↑ ${_CLR_RED}${iss}${_CLR_GREEN}"
      cert_buf=""
    else
      cert_buf+="${line}"$'\n'
    fi
  done < "${ca_bundle}"
  if [[ ! -z "${san_list}" ]]; then
    IFS=","

    read -ra sans <<< "${san_list}"

    for san in "${sans[@]}"; do
      san=$(echo "${san}" | sed 's/ //g')
      log_info "  Cert SAN '${_CLR_YELLOW}${san}${_CLR_GREEN}'"
    done  
  fi
  if [[ ! -z "${expirationDate}" ]]; then
      log_info "  Cert validity '${_CLR_YELLOW}${expirationDate}${_CLR_GREEN}'"
  fi

  # Extract only the Root CA (last cert if self-signed) as the trust anchor
  local root_cert="${_TMP_CERT_FOLDER}/verify-${idx}.pem"

  # openssl verify: leaf against the full bundle as untrusted intermediates
  # and the extracted root as the explicit trust anchor
  local verify_out

  verify_out=$(openssl verify -CAfile "${root_cert}" -untrusted "${ca_bundle}" "${leaf_cert}" 2>&1)
  if [[ $? -eq 0 ]]; then
    log_info "Openssl verifcation passed"
  else
    # Non-zero exit - but print the message and decide severity
    if echo "${verify_out}" | grep -q "OK"; then
      log_info "Openssl verifcation passed"
    else
      log_error "Chain verification FAILED '${verify_out}'"
      log_error "Inspect '${_CLR_YELLOW}${_TMP_CERT_FOLDER}/ca-bundle.crt${_CLR_GREEN}' before proceeding."
      _KO=1
    fi
  fi
  if [[ $_KO -eq 1 ]]; then
    log_error "Certificate not valid."
    exit 1
  fi
  log_info "Chain pre-flight verification passed, proceeding to apply secret"
}

# ---------------------------------------------------------------------------
buildTlsSecretYaml() {
  local _routeSecretName=$1
  local _namespace=$2

  TLS_KEY_B64_STRIPPED=$(cat ${_TMP_CERT_FOLDER}/key.pem | base64 | tr -d '\n')
  TLS_CRT_B64_STRIPPED=$(cat ${_TMP_CERT_FOLDER}/chain.pem | base64 | tr -d '\n')
  CA_CRT_B64_STRIPPED=$(cat ${_TMP_CERT_FOLDER}/ca-bundle.crt | base64 | tr -d '\n')

  _NUM_RET_CARRIAGE=$(echo $TLS_KEY_B64_STRIPPED | awk -e '/\r/,/\r/!d' | wc -l)
  if [[ $_NUM_RET_CARRIAGE -gt 0 ]]; then
    log_error "Line feed (^M or \\r) character found in pem certificate ${_TMP_CERT_FOLDER}/key.pem"
    exit 1    
  fi

  _NUM_RET_CARRIAGE=$(echo $TLS_CRT_B64_STRIPPED | awk -e '/\r/,/\r/!d' | wc -l)
  if [[ $_NUM_RET_CARRIAGE -gt 0 ]]; then
    log_error "Line feed (^M or \\r) character found in pem certificate ${_TMP_CERT_FOLDER}/chain.pem"
    exit 1    
  fi

  _NUM_RET_CARRIAGE=$(echo $CA_CRT_B64_STRIPPED | awk -e '/\r/,/\r/!d' | wc -l)
  if [[ $_NUM_RET_CARRIAGE -gt 0 ]]; then
    log_error "Line feed (^M or \\r) character found in pem certificate ${_TMP_CERT_FOLDER}/ca-bundle.pem"
    exit 1    
  fi

cat > "${_TMP_CERT_FOLDER}/zen-tls-secret.yaml" <<EOF
kind: Secret
apiVersion: v1
metadata:
  name: "${_routeSecretName}"
  namespace: ${_namespace}
data:
  tls.key: "${TLS_KEY_B64_STRIPPED}"
  tls.crt: "${TLS_CRT_B64_STRIPPED}"
  ca.crt:  "${CA_CRT_B64_STRIPPED}"
type: Opaque
EOF

  log_info "Secret manifest written to '${_CLR_YELLOW}${_TMP_CERT_FOLDER}/zen-tls-secret.yaml${_CLR_GREEN}'"
}

# ---------------------------------------------------------------------------
applyTlsRecret() {
  local _routeSecretName=$1
  local _namespace=$2
  log_info "Applying TLS secret '${_CLR_YELLOW}${_routeSecretName}${_CLR_GREEN}' to namespace '${_CLR_YELLOW}${_namespace}${_CLR_GREEN}'"
  oc delete secret -n ${_namespace} ${_routeSecretName} 2>/dev/null 1>/dev/null
  oc apply -f "${_TMP_CERT_FOLDER}/zen-tls-secret.yaml" 2>/dev/null 1>/dev/null
}

# ---------------------------------------------------------------------------
patchZenservice() {
  local _routeSecretName=$1
  local _namespace=$2
  log_info "Patching ZenService '${_CLR_YELLOW}${_TARGET_ZEN_SERVICE_NAME}${_CLR_GREEN}'"

  local patch
  patch='{"spec":{"zenCustomRoute":{"route_secret":"'${_routeSecretName}'"}}}'
  oc patch zenservices.zen.cpd.ibm.com ${_TARGET_ZEN_SERVICE_NAME} -n "${_namespace}" --type merge -p "${patch}" 2>/dev/null 1>/dev/null

  timestamp=$(TZ=UTC date '+%Y-%m-%dT%H:%M:%S%z')
  patch='{"spec":{"lastForcedPatchTime":"'${timestamp}'"}}'
  oc patch zenservices.zen.cpd.ibm.com ${_TARGET_ZEN_SERVICE_NAME} -n "${_namespace}" --type merge -p "${patch}" 2>/dev/null 1>/dev/null
}

# ---------------------------------------------------------------------------
waitForRouteCertUpdate() {
  local _routeSecretName=$1
  local _namespace=$2

  log_info "Awaiting application of the certificate '${_CLR_YELLOW}${_routeSecretName}${_CLR_GREEN}' to the route '${_CLR_YELLOW}cpd${_CLR_GREEN}'"

  # Get the expected cert (decoded from secret)
  local expected_cert
  expected_cert=$(oc get secret ${_routeSecretName} -n "${_namespace}" -o jsonpath='{.data.tls\.crt}' | base64 -d | tr -d '\r' | sed 's/[[:space:]]*$//')

  local retries=300
  local delay=2
  local attempt=0

  while [[ ${attempt} -lt ${retries} ]]; do
      (( attempt++ )) || true
      local route_cert
      route_cert=$(oc get route cpd -n "${_namespace}" -o jsonpath='{.spec.tls.certificate}' 2>/dev/null | tr -d '\r' | sed 's/[[:space:]]*$//' || true)

      if [[ "${route_cert}" = "${expected_cert}" ]]; then
        log_info "Certificate '${_CLR_YELLOW}${_routeSecretName}${_CLR_GREEN}' applied successfully to route '${_CLR_YELLOW}cpd${_CLR_GREEN}'"
        return
      fi

      sleep "${delay}"
  done

  log_error "Timed out after $((retries * delay))s waiting for Route/cpd to reflect new certificate"
}

# ---------------------------------------------------------------------------
waitForProgressComplete() {
  local _namespace=$1

  log_info "Waiting for Zen service update completion"
  _MESSAGE=""
  _ENTRY=1
    _MESSAGE=$(echo "${_ZEN_STATUS}" | jq .zenMessage | sed 's/"//g')
  while true 
  do
    timestamp=$(date '+%Y-%m-%dT%H:%M:%S%z')

    _ZEN_STATUS=$(oc get zenservice -n ${_namespace} ${_TARGET_ZEN_SERVICE_NAME} -o jsonpath='{.status}')
    _PROGRESS=$(echo "${_ZEN_STATUS}" | jq .progress | sed 's/"//g')
    _STATUS=$(echo "${_ZEN_STATUS}" | jq .zenStatus | sed 's/"//g')
    _MESSAGE=$(echo "${_ZEN_STATUS}" | jq .zenMessage | sed 's/"//g')
    _PROGRESS_MESSAGE=$(echo "${_ZEN_STATUS}" | jq .progressMessage | sed 's/"//g')

    if [[ ${_PROGRESS} = "100%" ]] && [[ $_ENTRY -eq 1 ]]; then
      _PROGRESS="0%"

      message="${_CLR_GREEN}Wait operator reconciliation ...${_CLR_NC}\033[0K\r"
      log_entry="[${timestamp}] [INFO] ${message}"

      echo -e -n "${log_entry}"
      sleep 5
      echo -e -n "              \033[0K\r"
    else
      if [[ "${_STATUS}" = "Completed" && ${_PROGRESS} = "100%" ]]; then
        log_info "${_CLR_GREEN}Zen service progress completed '${_CLR_YELLOW}${_PROGRESS}${_CLR_GREEN}'                                   ${_CLR_NC}"
        break
      else
        _ENTRY=0

        message="${_CLR_GREEN}Zen service reconciliation '${_CLR_YELLOW}${_PROGRESS}${_CLR_GREEN}' [${_PROGRESS_MESSAGE}]${_CLR_NC}\033[0K\r"
        log_entry="[${timestamp}] [INFO] ${message}"

        echo -e -n "${log_entry}"

        sleep 5
      fi
    fi

  done
  if [[ ! -z "${_MESSAGE}" ]]; then
    log_info "Zen service final reconciliation message: ${_CLR_YELLOW}${_MESSAGE}${_CLR_GREEN}"
  fi

}

# ---------------------------------------------------------------------------
verifyOperatorScriptForWorkaround() {

  _ns=$1

  _ZEN_CURR_VER=$(oc get zenservice -n ${_namespace} ${_TARGET_ZEN_SERVICE_NAME} -o jsonpath='{.status.currentVersion}' | sed 's/"//g')

  if [[ ! -z "${_ZEN_CURR_VER}" ]]; then
    _ZENOPPOD=$(oc get pod -n ${_ns} | grep "zen-operator" | grep -v "zen-operator-cat" | awk '{print $1}')

    log_info "Verify source code for /opt/ansible/${_ZEN_CURR_VER}/roles/0030-gateway/files/create_route.sh"
    oc cp -n ${_ns} ${_ZENOPPOD}:/opt/ansible/${_ZEN_CURR_VER}/roles/0030-gateway/files/create_route.sh ${_TMP_CERT_FOLDER}/create_route-test.sh 2>/dev/null 1>/dev/null
    _WRONG_LINE=$(cat ${_TMP_CERT_FOLDER}/create_route-test.sh | grep 'ROUTE_NAME=${NAMESPACE}-cpd')
    if [[ ! -z "${_WRONG_LINE}" ]]; then
      log_warning "Ansible operator script version '${_ZEN_CURR_VER}' contains bugs: ${_WRONG_LINE}"
      log_info "Ansible operator script patched with correct route name 'ROUTE_NAME=cpd' and other corrections."
      return 1
    fi
  fi
  return 0
}

# ---------------------------------------------------------------------------
workaroundZenOperator() {

  _ZEN_CURR_VER=$(oc get zenservice -n ${_namespace} ${_TARGET_ZEN_SERVICE_NAME} -o jsonpath='{.status.currentVersion}' | sed 's/"//g')

  if [[ ! -z "${_ZEN_CURR_VER}" ]]; then

    log_warning "Use workaround for Zen operator (https://www.ibm.com/support/pages/node/7302667)"
    _ns=$1

    _ZENOPPOD=$(oc get pod -n ${_ns} | grep "zen-operator" | grep -v "zen-operator-cat" | awk '{print $1}')

    oc cp -n ${_ns} ${_ZENOPPOD}:/opt/ansible/${_ZEN_CURR_VER}/roles/0030-gateway/files/create_route.sh ${_TMP_CERT_FOLDER}/create_route-old.sh 2>/dev/null 1>/dev/null
    cat ${_TMP_CERT_FOLDER}/create_route-old.sh | sed 's/ROUTE_NAME=${NAMESPACE}-cpd/ROUTE_NAME=cpd/g' > ${_TMP_CERT_FOLDER}/create_route-1.sh

    cat ${_TMP_CERT_FOLDER}/create_route-1.sh | sed 's/exit 0/# exit 0/g' > ${_TMP_CERT_FOLDER}/create_route-2.sh

    cat ${_TMP_CERT_FOLDER}/create_route-2.sh | sed 's/oc delete pods -l component=zen-core -n $namespace/oc delete pods -l component=zen-core -n $NAMESPACE/g' > ${_TMP_CERT_FOLDER}/create_route-3.sh

    cat ${_TMP_CERT_FOLDER}/create_route-3.sh | sed 's/waitfordeploy "zen-core" "$namespace"/waitfordeploy "zen-core" "$NAMESPACE"/g' > ${_TMP_CERT_FOLDER}/create_route-4.sh

    cat ${_TMP_CERT_FOLDER}/create_route-4.sh | sed 's/no change to route type or url prefix, skip pod restart/WORKAROUND, original code create_route.sh patched to FORCE zen-core and ibm-nginx pods to restart/g' > ${_TMP_CERT_FOLDER}/create_route.sh

    oc cp -n ${_ns} ${_TMP_CERT_FOLDER}/create_route.sh ${_ZENOPPOD}:/opt/ansible/${_ZEN_CURR_VER}/roles/0030-gateway/files/create_route.sh 2>/dev/null 1>/dev/null

    oc rsh -n ${_ns} ${_ZENOPPOD} chmod +x /opt/ansible/${_ZEN_CURR_VER}/roles/0030-gateway/files/create_route.sh 2>/dev/null 1>/dev/null

    # oc rsh -n ${_ns} ${_ZENOPPOD} /opt/ansible/${_ZEN_CURR_VER}/roles/0030-gateway/files/create_route.sh ${_ns} yes cpd true
  else
    log_warning "Cannot get version of '${_TARGET_ZEN_SERVICE_NAME}', skip patching operations"
  fi
}

# ---------------------------------------------------------------------------
forceOperators() {
  for label in "name=ibm-zen-operator" "name=ibm-cp4a-operator"; do
    log_info "Deleting pods with label '${_CLR_YELLOW}${label}${_CLR_GREEN}'"
    oc delete pod -n "${CP4BA_NAMESPACE}" -l "${label}" --ignore-not-found=true 2>/dev/null 1>/dev/null
  done
}

# ---------------------------------------------------------------------------
createTemporaryFolder() {
  _TMP_CERT_FOLDER="${_INST_TMP_FOLDER}/cp4ba-tls-ep-$USER-$RANDOM"
  mkdir -p ${_TMP_CERT_FOLDER}
  log_info "Working in folder '${_TMP_CERT_FOLDER}'"
}

# ---------------------------------------------------------------------------
removeTemporaryFolder() {
  if [[ ! -z "${_TMP_CERT_FOLDER}" && -d "${_TMP_CERT_FOLDER}" ]]; then
    rm -fr "${_TMP_CERT_FOLDER}"
    log_info "Removed folder '${_TMP_CERT_FOLDER}'"
    _TMP_CERT_FOLDER=""
  fi
}

# ---------------------------------------------------------------------------
checkPrerequisites() {
  local missing=0
  for tool in oc jq openssl awk sed base64; do
      if ! command -v "${tool}" &>/dev/null; then
          log_error "Required tool not found: ${tool}"
          (( missing++ )) || true
      fi
  done
  if [[ ${missing} -gt 0 ]]; then
    log_error "Install missing tools and re-run."
    exit 1
  fi
}

# ---------------------------------------------------------------------------
onExit () {
  removeTemporaryFolder
}

# ---------------------------------------------------------------------------
namespaceExist () {
# ns name: $1
  if [ $(oc get ns $1 2>/dev/null | grep $1 2>/dev/null | wc -l 2>/dev/null ) -lt 1 ];
  then
      return 0
  fi
  return 1
}

# ---------------------------------------------------------------------------
verifyMandatoryParams() {
  if [[ -z "${_TARGET_NAMESPACE}" ]] || [[ -z "${_TARGET_ZEN_SERVICE_NAME}" ]] || [[ -z "${_TARGET_NEW_SECRET_NAME}" ]]; then
    log_error "Mandatory parameters not set"
    usage
    exit 1
  fi
  namespaceExist "${_TARGET_NAMESPACE}"
  if [[ $? -eq 0 ]]; then
    log_error "Namespace '${_TARGET_NAMESPACE}' doesn't exists."
    exit 1
  fi

}

# ---------------------------------------------------------------------------
showActualZenConfiguration() {
  _namespace=$1
  _phase=$2
  log_info "$_phase Zen configuration"

  _SPEC=$(oc get zenservices.zen.cpd.ibm.com ${_TARGET_ZEN_SERVICE_NAME} -n "${_namespace}" -o json | jq .spec)
  lastPatched=$(echo "${_SPEC}" | jq .lastForcedPatchTime | sed 's/"//g' | sed 's/null//g')
  if [[ ! -z "${lastPatched}" ]]; then
    log_info "  Last time patched: ${_CLR_YELLOW}${lastPatched}${_CLR_GREEN}"
  fi

  _ZCR=$(echo "${_SPEC}" | jq .zenCustomRoute)
  routeHost=$(echo "${_ZCR}" | jq .route_host | sed 's/"//g')
  routeSecret=$(echo "${_ZCR}" | jq .route_secret | sed 's/"//g')
  routeReencrypt=$(echo "${_ZCR}" | jq .route_reencrypt | sed 's/"//g')
  routeCA=$(echo "${_ZCR}" | jq .route_ca | sed 's/"//g')
  routeCert=$(echo "${_ZCR}" | jq .route_cert | sed 's/"//g')
  routeKey=$(echo "${_ZCR}" | jq .route_key | sed 's/"//g')

  useCAEmbeddedInCR=$([ ${#routeCA} -gt 0 ] && echo "true" || echo "false")
  useCertEmbeddedInCR=$([ ${#routeCert} -gt 0 ] && echo "true" || echo "false")
  useKeyEmbeddedInCR=$([ ${#routeKey} -gt 0 ] && echo "true" || echo "false")

  log_info "  Host: ${_CLR_YELLOW}${routeHost}${_CLR_GREEN}"
  log_info "  Secret: ${_CLR_YELLOW}${routeSecret}${_CLR_GREEN}"
  log_info "  Reencrypt: ${_CLR_YELLOW}${routeReencrypt}${_CLR_GREEN}"
  log_info "  Use embedded cert [CA=${_CLR_YELLOW}${useCAEmbeddedInCR}${_CLR_GREEN}, Cert=${_CLR_YELLOW}${useCertEmbeddedInCR}${_CLR_GREEN}, Key=${_CLR_YELLOW}${useKeyEmbeddedInCR}${_CLR_GREEN}]"
}

# ---------------------------------------------------------------------------
configureZenCertificate() {
  local _secret="${_TARGET_NEW_SECRET_NAME}"
  local _ns="${_TARGET_NAMESPACE}"
  showActualZenConfiguration "${_ns}" "Current"
  createTemporaryFolder
  checkPrerequisites  
  getIngressCertificateName
  retrieveTlsCertAndKey
  retrieveCABundle
  verifyChainWithOpenssl
  buildTlsSecretYaml "${_secret}" "${_ns}"
  applyTlsRecret "${_secret}" "${_ns}"
  patchZenservice "${_secret}" "${_ns}"
  showActualZenConfiguration "${_ns}" "Updated"

  if [[ "${CP4BA_INST_ZS_USE_WORKAROUND}" = "true" || "${_USE_WORKAROUND}" = "true" ]]; then
    # Cloud Pak Installation: create_route.sh Fails with Non-Zero Return Code
    # https://www.ibm.com/support/pages/node/7302667
    verifyOperatorScriptForWorkaround "${_ns}"
    if [[ $? -eq 1 ]]; then
      # update patched script 'create_route.sh' (do not restart the pod)
      workaroundZenOperator "${_ns}"
    else
      forceOperators "${_ns}"
    fi
  fi

  if [[ "${_NO_WAIT_PROGRESS}" = "false" ]]; then
    waitForRouteCertUpdate "${_secret}" "${_ns}"
    waitForProgressComplete "${_ns}"
  fi

  removeTemporaryFolder
}

log_msg "=============================================================="
if [[ "${CP4BA_INST_ZS_CONFIGURE}" = "true" || "${_FORCE_UPDATE}" = "true" ]]; then
  verifyMandatoryParams
  trap 'onExit' EXIT
  setTemporaryFolder
  configureZenCertificate
else
  log_warning "Set CP4BA_INST_ZS_CONFIGURE=true or use -u to force update"
fi
exit 0
