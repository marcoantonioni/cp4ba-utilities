#!/bin/bash

#set -euo pipefail


_CLR_RED="\033[0;31m"   #'0;31' is Red's ANSI color code
_CLR_GREEN="\033[0;32m"   #'0;32' is Green's ANSI color code
_CLR_YELLOW="\033[1;33m"   #'1;32' is Yellow's ANSI color code
_CLR_BLUE="\033[0;34m"   #'0;34' is Blue's ANSI color code
_CLR_NC="\033[0m"

_ECHO=0
_TARGET_NAMESPACE=""
_TARGET_ZEN_SERVICE_NAME=""
_TARGET_NEW_SECRET_NAME=""
_SOURCE_SECRET_NAME=""
_SOURCE_SECRET_NAMESPACE=""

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
    ${_CLR_NC}"
}

_OK_PARAMS=0
_SOURCE_SECRET=0
_EXIST_SOURCE_SECRET=0
_EXIST_TARGET_SECRET=0
_EXIST_TARGET_ZEN_SERVICE=0
_WAIT_PROGRESS=false
_NO_WAIT_PROGRESS=false

#--------------------------------------------------------
# read command line params
while getopts n:z:s:f:k:wx flag
do
    case "${flag}" in
        n) _TARGET_NAMESPACE=${OPTARG};;
        z) _TARGET_ZEN_SERVICE_NAME=${OPTARG};;
        s) _TARGET_NEW_SECRET_NAME=${OPTARG};;
        f) _SOURCE_SECRET_NAME=${OPTARG};;
        k) _SOURCE_SECRET_NAMESPACE=${OPTARG};;
        w) _WAIT_PROGRESS=true;;
        x) _NO_WAIT_PROGRESS=true;;
    esac
done

#-------------------------------
resourceExist () {
#    namespace name: $1
#    resource type: $2
#    resource name: $3
  if [ $(oc get $2 -n $1 $3 2> /dev/null | grep $3 | wc -l) -lt 1 ];
  then
      return 0
  fi
  return 1
}

#-------------------------------
verifyMandatoryParams() {
  if [[ "${_WAIT_PROGRESS}" = "true" ]]; then
    _TARGET_NEW_SECRET_NAME="n-a"
  fi
  if [[ ! -z "${_TARGET_NAMESPACE}" ]] && [[ ! -z "${_TARGET_ZEN_SERVICE_NAME}" ]] && [[ ! -z "${_TARGET_NEW_SECRET_NAME}" ]]; then
    _OK_PARAMS=1
  fi

  [[ $_ECHO -gt 0 ]] && echo "-> verifyMandatoryParams ${_OK_PARAMS}"
}

#-------------------------------
verifySourceSecret() {
  _SOURCE_SECRET=0
  if [[ ! -z "${_SOURCE_SECRET_NAME}" ]] || [[ ! -z "${_SOURCE_SECRET_NAMESPACE}" ]]; then
    if [[ ! -z "${_SOURCE_SECRET_NAME}" ]] && [[ ! -z "${_SOURCE_SECRET_NAMESPACE}" ]]; then
      _SOURCE_SECRET=1
    fi
  fi
  [[ $_ECHO -gt 0 ]] && echo "-> verifySourceSecret ${_SOURCE_SECRET}"
}

#-------------------------------
existSourceSecret() {
  resourceExist "${_SOURCE_SECRET_NAMESPACE}" "secret" "${_SOURCE_SECRET_NAME}"
  _EXIST_SOURCE_SECRET=$?

  [[ $_ECHO -gt 0 ]] && echo "-> existSourceSecret ${_EXIST_SOURCE_SECRET}"
}

#-------------------------------
existTargetSecret() {
  resourceExist "${_TARGET_NAMESPACE}" "secret" "${_TARGET_NEW_SECRET_NAME}"
  _EXIST_TARGET_SECRET=$?

  [[ $_ECHO -gt 0 ]] && echo "-> existTargetSecret ${_EXIST_TARGET_SECRET}"
}

#-------------------------------
existTargetZenService() {
  resourceExist "${_TARGET_NAMESPACE}" "zenservice" "${_TARGET_ZEN_SERVICE_NAME}"
  _EXIST_TARGET_ZEN_SERVICE=$?

  [[ $_ECHO -gt 0 ]] && echo "-> existTargetZenService ${_EXIST_TARGET_ZEN_SERVICE}"
}

#-------------------------------
cloneSecretToTarget() {
  [[ $_ECHO -gt 0 ]] && echo "-> cloneSecretToTarget"

  _RND_="$USER-$RANDOM"

  oc get secret -n ${_SOURCE_SECRET_NAMESPACE} ${_SOURCE_SECRET_NAME} -o jsonpath='{.data.tls\.crt}' | base64 -d | awk 'split_after==1{n++;split_after=0} /-----END CERTIFICATE-----/ {split_after=1} {if(length($0) > 0) print > "'${_INST_TMP_FOLDER}'/cp4ba-ep-'${_RND_}'-cert" n ".pem"}'
  
  oc get secret -n ${_SOURCE_SECRET_NAMESPACE} ${_SOURCE_SECRET_NAME} -o jsonpath='{.data.tls\.key}' | base64 -d > ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.key

  mv ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert1.pem ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-ca.crt
  mv ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert.pem ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.crt

  existTargetSecret
  if [[ $_EXIST_TARGET_SECRET -eq 1 ]]; then
    oc delete secret -n ${_TARGET_NAMESPACE} ${_TARGET_NEW_SECRET_NAME} 2>/dev/null 1>/dev/null
  fi

   oc -n ${_TARGET_NAMESPACE} create secret generic ${_TARGET_NEW_SECRET_NAME} \
     --from-file=tls.crt=${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.crt \
     --from-file=tls.key=${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.key \
     --from-file=ca.crt=${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-ca.crt \
     --dry-run=client -o yaml | oc apply -f - 2>/dev/null 1>/dev/null
#  oc -n ${_TARGET_NAMESPACE} create secret tls ${_TARGET_NEW_SECRET_NAME} \
#    --cert=${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.crt \
#    --key=${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.key \
#    --dry-run=client -o yaml | oc apply -f - 2>/dev/null 1>/dev/null

  _ISSUER=$(openssl x509 -text -noout -in ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.crt | grep "Issuer:" | sed 's/^[ \t]*Issuer: //g')
  _SUBJECT=$(openssl x509 -text -noout -in ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.crt | grep "Subject:" | sed 's/^[ \t]*Subject: //g')
  _SAN=$(openssl x509 -text -noout -in ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.crt | grep "DNS:" | sed 's/^[ \t]*//g')
  log_msg "${_CLR_GREEN}Certificate Issuer: '${_CLR_YELLOW}${_ISSUER}${_CLR_GREEN}'${_CLR_NC}"
  log_msg "${_CLR_GREEN}Certificate Subject: '${_CLR_YELLOW}${_SUBJECT}${_CLR_GREEN}'${_CLR_NC}"
  log_msg "${_CLR_GREEN}Certificate SAN: '${_CLR_YELLOW}${_SAN}${_CLR_GREEN}'${_CLR_NC}"

  rm ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-ca.crt 2>/dev/null
  rm ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.crt 2>/dev/null
  rm ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert-tls.key 2>/dev/null
  rm ${_INST_TMP_FOLDER}/cp4ba-ep-${_RND_}-cert*.pem 2>/dev/null

}

applySecretToZenService() {
  [[ $_ECHO -gt 0 ]] && echo "-> applySecretToZenService"

  existTargetZenService
  if [[ $_EXIST_TARGET_ZEN_SERVICE -eq 1 ]]; then
    _ROUTE_HOST=$(oc get -n ${_TARGET_NAMESPACE} zenservice ${_TARGET_ZEN_SERVICE_NAME} -o jsonpath='{.spec.zenCustomRoute.route_host}')
    if [[ -z "${_ROUTE_HOST}" ]]; then
      _ROUTE_HOST=$(oc get -n ${_TARGET_NAMESPACE} zenservice ${_TARGET_ZEN_SERVICE_NAME} -o jsonpath='{.status.url}')
      if [[ -z "${_ROUTE_HOST}" ]]; then
        log_warning "ZenService custom route host is empty"
      fi
    fi
    if [[ ! -z "${_ROUTE_HOST}" ]]; then
      _OLD_SECRET=$(oc get -n ${_TARGET_NAMESPACE} zenservice ${_TARGET_ZEN_SERVICE_NAME} -o jsonpath='{.spec.zenCustomRoute.route_secret}')

      oc patch ZenService -n ${_TARGET_NAMESPACE} ${_TARGET_ZEN_SERVICE_NAME} --type='json' -p='[{"op": "add", "path": "/spec/zenCustomRoute","value":{"route_host":"'${_ROUTE_HOST}'","route_secret":"'${_TARGET_NEW_SECRET_NAME}'","route_reencrypt":true}}]' 2>/dev/null 1>/dev/null
      if [[ $? -ne 0 ]]; then
        log_error "${_CLR_RED}ERROR, patching zenservice '${_CLR_YELLOW}${_TARGET_ZEN_SERVICE_NAME}${_CLR_RED}' in namespace '${_CLR_YELLOW}${_TARGET_NAMESPACE}${_CLR_RED}'${_CLR_NC}"
        exit 1
      fi
      log_info "${_CLR_GREEN}Route host '${_CLR_YELLOW}${_ROUTE_HOST}${_CLR_GREEN}' updated with new secret '${_CLR_YELLOW}${_TARGET_NEW_SECRET_NAME}${_CLR_GREEN}', old secret '${_CLR_YELLOW}${_OLD_SECRET}${_CLR_GREEN}'${_CLR_NC}"
    fi
  else
    log_error "${_CLR_RED}ERROR, zenservice '${_CLR_YELLOW}${_TARGET_ZEN_SERVICE_NAME}${_CLR_RED}' not found in namespace '${_CLR_YELLOW}${_TARGET_NAMESPACE}${_CLR_RED}'${_CLR_NC}"
    exit 1
  fi
}

waitForProgress() {
  _ENTRY=1
  while true 
  do
    _PROGRESS=$(oc get zenservice -n ${_TARGET_NAMESPACE} ${_TARGET_ZEN_SERVICE_NAME} -o jsonpath='{.status.progress}')
    if [[ ${_PROGRESS} = "100%" ]] && [[ $_ENTRY -eq 1 ]]; then
      _PROGRESS="0%"
      echo -e -n "${_CLR_GREEN}Wait operator${_CLR_NC}\033[0K\r"
      sleep 5
      echo -e -n "              \033[0K\r"
    else
      if [[ ${_PROGRESS} = "100%" ]]; then
        echo -e "${_CLR_GREEN}Progress completed${_CLR_NC}"
        break
      else
        _ENTRY=0
        echo -e -n "${_CLR_GREEN}Progress '${_CLR_YELLOW}${_PROGRESS}${_CLR_GREEN}' ${_CLR_NC}\033[0K\r"
        sleep 5
      fi
    fi

  done
}

configureZenCertificate () {

  verifyMandatoryParams
  if [[ $_OK_PARAMS -eq 0 ]]; then
    usage
    exit 1
  fi

  if [[ "${_WAIT_PROGRESS}" = "true" ]]; then
    log_info "${_CLR_GREEN}Wait for ZenService update completion${_CLR_NC}" 
    waitForProgress
  else
    log_info "${_CLR_GREEN}Apply certificate to ZenService${_CLR_NC}" 
    verifySourceSecret

    if [[ $_SOURCE_SECRET -eq 1 ]]; then
      existSourceSecret

      if [[ $_EXIST_SOURCE_SECRET -eq 0 ]]; then
        _SOURCE_SECRET_NAMESPACE="openshift-ingress"      
        OCP_CLUSTER_NAME=$(oc cluster-info | sed 's/.*https:\/\/api.itz-//g' | sed 's/\..*//g' | head -n1)
        _SOURCE_SECRET_NAME="itz-${OCP_CLUSTER_NAME}-serving-cert"
        CERT_PRESENT=$(oc get secret --no-headers -n ${_SOURCE_SECRET_NAMESPACE} ${_SOURCE_SECRET_NAME} | wc -l)
        if [[ CERT_PRESENT -gt 0 ]]; then
          _EXIST_SOURCE_SECRET=1
          log_info "${_CLR_GREEN}Certificate for ZenService '${_CLR_YELLOW}${_SOURCE_SECRET_NAME}${_CLR_GREEN}' found in namespace '${_CLR_YELLOW}${_SOURCE_SECRET_NAMESPACE}${_CLR_GREEN}'${_CLR_NC}" 
        fi
      fi

      if [[ $_EXIST_SOURCE_SECRET -eq 1 ]]; then
        cloneSecretToTarget
      else
        log_error "${_CLR_RED}ERROR, source secret '${_CLR_YELLOW}${_SOURCE_SECRET_NAME}${_CLR_RED}' not found in namespace '${_CLR_YELLOW}${_SOURCE_SECRET_NAMESPACE}${_CLR_RED}'${_CLR_NC}"
        exit 1
      fi
    fi

    existTargetSecret
    if [[ $_EXIST_TARGET_SECRET -eq 1  ]]; then
      applySecretToZenService
      if [[ "${_NO_WAIT_PROGRESS}" = "false" ]]; then
        waitForProgress
      fi
    fi
  fi
}

log_msg "=============================================================="
log_error "DEPRECATED !"
log_info "Use cp4ba-tls-full-chain-update-ep.sh"
exit 1

setTemporaryFolder
configureZenCertificate
exit 0