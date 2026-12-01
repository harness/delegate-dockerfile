#!/bin/bash -e
# Copyright 2021 Harness Inc. All rights reserved.
# Use of this source code is governed by the PolyForm Free Trial 1.0.0 license
# that can be found in the licenses directory at the root of this repository, also available at
# https://polyformproject.org/wp-content/uploads/2020/05/PolyForm-Free-Trial-1.0.0.txt.

function append_config() {
  CONFIG_KEY=$1
  CONFIG_VALUE=$2
  if [ -n "$CONFIG_VALUE" ] ; then
    echo "$CONFIG_KEY: $CONFIG_VALUE" >> config.yml
  fi
}

export WORKING_DIR=${WORKING_DIR:-"/opt/harness-delegate/"}
cd ${WORKING_DIR}

if [ ! -w . ]; then
  echo "Missing required write permissions for running user $(id -run) or group $(id -rgn) on delegate working directory $PWD.
  Configure writable working directory with WORKING_DIR environment variable. Shutting down."
  exit 1
fi

# 0. Proxy setup
source /opt/harness-delegate/proxy_setup.sh

# 1. Get & execute init script if present (
if [ ! -e init.sh -a ! -z "$INIT_SCRIPT" ]; then
  echo "Creating init.sh from INIT_SCRIPT environment variable"
  echo "#!/bin/bash -e" > init.sh
  echo "$INIT_SCRIPT" >> init.sh
fi

if [ -e init.sh ]; then
    echo "Starting initialization script for delegate"
    CURRENT_WORKING_DIRECTORY=$(pwd)
    source ./init.sh
    #if user does set -e, then revert that
    set +e
    cd "$CURRENT_WORKING_DIRECTORY"
    if [ $? -eq 0 ];
    then
      echo "Completed executing initialization script"
    else
      echo "Error while executing initialization script. Delegate wont be started."
      exit 1
    fi
fi

# 2. Build config.yml
if [ ! -e config.yml ]; then
  echo "Copying default config.yml from /opt/harness-delegate/config.yml to $PWD/config.yml"
  cp /opt/harness-delegate/config.yml .
fi

DELEGATE_HTTP_PORT=${DELEGATE_HTTP_PORT:-3460}
sed -i.bak "s/port: 3460/port: $DELEGATE_HTTP_PORT/" config.yml

echo "accountId: $ACCOUNT_ID" >> config.yml
if [ ! -e $DELEGATE_TOKEN ]; then
  echo "delegateToken: $DELEGATE_TOKEN" >> config.yml
else
  echo "delegateToken: $ACCOUNT_SECRET" >> config.yml
fi
echo "delegateName: $DELEGATE_NAME" >> config.yml
echo "managerUrl: $MANAGER_HOST_AND_PORT/api/" >> config.yml
echo "verificationServiceUrl: $MANAGER_HOST_AND_PORT/verification/" >> config.yml
echo "cvNextGenUrl: $MANAGER_HOST_AND_PORT/cv/api/" >> config.yml
if [ ! -e $LOG_STREAMING_SERVICE_URL ]; then
  echo "logStreamingServiceBaseUrl: $LOG_STREAMING_SERVICE_URL" >> config.yml
else
  echo "logStreamingServiceBaseUrl: $MANAGER_HOST_AND_PORT/log-service/" >> config.yml
fi
echo "heartbeatIntervalMs: 50000" >> config.yml
echo "localDiskPath: /tmp" >> config.yml
echo "maxCachedArtifacts: 2" >> config.yml
echo "pollForTasks: ${POLL_FOR_TASKS:-false}" >> config.yml
echo "doUpgrade: false" >> config.yml
echo "dynamicHandlingOfRequestEnabled: ${DYNAMIC_REQUEST_HANDLING:-false}" >> config.yml

append_config "description" "$DELEGATE_DESCRIPTION"
append_config "clientToolsDownloadDisabled" $CLIENT_TOOLS_DOWNLOAD_DISABLED
append_config "installClientToolsInBackground" $INSTALL_CLIENT_TOOLS_IN_BACKGROUND
append_config "clientCertificateFilePath" $DELEGATE_CLIENT_CERTIFICATE_PATH
append_config "clientCertificateKeyFilePath" $DELEGATE_CLIENT_CERTIFICATE_KEY_PATH
append_config "grpcAuthorityModificationDisabled" ${GRPC_AUTHORITY_MODIFICATION_DISABLED:-false}
append_config "enforceHostnameVerification" ${DELEGATE_ENFORCE_HOSTNAME_VERIFICATION:-false}
# Intended for debugging, has to be set explicitly as its never set in generated yaml.
append_config "trustAllCertificates" ${TRUST_ALL_CERTIFICATES:-false}
append_config "workingDir" ${WORKING_DIR:-/opt/harness-delegate/}
append_config "sidecarMode" ${SIDECAR_MODE:-false}
append_config "proxyTlsConnect" ${PROXY_TLS_CONNECT:-false}
append_config "customShell" ${DELEGATE_SHELL:-}

# Zero Trust Service Configuration
append_config "ztsUrl" $ZTS_URL
append_config "ztsTimeoutSeconds" ${ZTS_TIMEOUT_SECONDS:-5}
append_config "ztsRetryCount" ${ZTS_RETRY_COUNT:-2}
append_config "ztsEnforce" ${ZTS_ENFORCE:-true}

# 3. load custom certificates
TRUST_STORE_FILE=""
source /opt/harness-delegate/load_certificates.sh "$WORKING_DIR/ca-bundle"
if [ ! -z $TRUST_STORE_FILE ] && [ -f $TRUST_STORE_FILE ]; then
  JAVA_OPTS="$JAVA_OPTS -Djavax.net.ssl.trustStore=$TRUST_STORE_FILE"
fi

# 4. check connectivity
source /opt/harness-delegate/connectivity_check.sh

# 5. Start the delegate
JAVA_OPTS=${JAVA_OPTS//UseCGroupMemoryLimitForHeap/UseContainerSupport}
# CVE-2026-114938 (java4shell): disable the AVX-512 Base64 decoder intrinsic until the
# JRE is Temurin 17.0.21.1+. UseBASE64Intrinsics is a product flag on JDK 17
# (globals.hpp), so UnlockDiagnosticVMOptions is not required. Placed after JAVA_OPTS
# so a customer cannot re-enable the intrinsic. Harmless on ARM
# (-XX:+IgnoreUnrecognizedVMOptions is already set; ARM is not affected).
JAVA_CMD="java $PROXY_SYS_PROPS -XX:MaxRAMPercentage=70.0 -XX:MinRAMPercentage=40.0 -XX:+IgnoreUnrecognizedVMOptions -XX:+HeapDumpOnOutOfMemoryError -XX:+UseParallelGC -XX:MaxGCPauseMillis=500 -Dfile.encoding=UTF-8 -Dcom.sun.jndi.ldap.object.disableEndpointIdentification=true -DLANG=en_US.UTF-8 --illegal-access=debug --add-opens java.base/java.lang=ALL-UNNAMED --add-opens java.base/java.util=ALL-UNNAMED --add-opens java.base/java.nio=ALL-UNNAMED --add-opens java.base/java.util.concurrent.atomic=ALL-UNNAMED --add-opens java.base/java.time=ALL-UNNAMED --add-opens java.base/java.io=ALL-UNNAMED --add-opens java.base/java.lang.invoke=ALL-UNNAMED --add-opens java.base/java.math=ALL-UNNAMED --add-opens java.base/java.nio.file=ALL-UNNAMED --add-opens java.base/java.util.concurrent=ALL-UNNAMED --add-opens java.xml/com.sun.org.apache.xpath.internal=ALL-UNNAMED --add-opens=java.base/java.lang.reflect=ALL-UNNAMED --add-exports java.xml/com.sun.org.apache.xerces.internal.parsers=ALL-UNNAMED --add-exports java.base/sun.nio.ch=ALL-UNNAMED $JAVA_OPTS -XX:-UseBASE64Intrinsics -cp ${CLASSPATH} org.springframework.boot.loader.JarLauncher server config.yml"
if [ "${TINI_ENABLED:-true}" = "true" ] && command -v tini >/dev/null 2>&1; then
  exec tini -- $JAVA_CMD
else
  exec $JAVA_CMD
fi