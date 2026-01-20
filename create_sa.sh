#!/bin/bash

set -e

usage() {
  echo "Uso:"
  echo "  $0 <app> <namespace_destino> [namespace_sa]"
  echo ""
  echo "Parámetros:"
  echo "  app: Nombre de la aplicación"
  echo "  namespace_destino: Namespace donde se creará el RoleBinding para dar permisos"
  echo "  namespace_sa: (Opcional) Namespace donde crear/buscar el ServiceAccount y Secret. Por defecto: 'default'"
  echo ""
  echo "Comportamiento:"
  echo "  - Si el SA no existe en namespace_sa, se crea junto con su Secret"
  echo "  - Siempre se crea un RoleBinding en namespace_destino apuntando al SA en namespace_sa"
  echo ""
  echo "Ejemplos:"
  echo "  $0 dso devpetclinic01        # Crea SA en 'default', RoleBinding en 'devpetclinic01'"
  echo "  $0 dso devpetclinic02        # Usa SA existente en 'default', RoleBinding en 'devpetclinic02'"
  echo "  $0 dso devpetclinic01 uat    # Crea SA en 'uat', RoleBinding en 'devpetclinic01'"
  exit 1
}

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  usage
fi

app=$1
namespace_destino=$2
namespace_sa=${3:-"default"}  # Si no se proporciona el tercer parámetro, usa 'default'

sa_name="dso-azd-sa-${app}-000"
secret_name="${sa_name}-token-azd-000"
rb_name="dso-azd-rb-${sa_name}-admin-on-${namespace_destino}"

echo "Configuración:"
echo "  App: $app"
echo "  Namespace destino (RoleBinding): $namespace_destino"
echo "  Namespace SA/Secret: $namespace_sa"
echo ""

# Verificar si el ServiceAccount ya existe
sa_exists=$(kubectl get sa "$sa_name" -n "$namespace_sa" 2>/dev/null || echo "")

if [ -z "$sa_exists" ]; then
  echo "El ServiceAccount '$sa_name' no existe en '$namespace_sa'. Creándolo..."
  
  echo "Creando ServiceAccount en namespace '$namespace_sa'..."
  
  printf "apiVersion: v1\nkind: ServiceAccount\nmetadata:\n  name: %s\n  namespace: %s\n" \
    "$sa_name" "$namespace_sa" > create_sa.yaml

  kubectl apply -f create_sa.yaml -n "$namespace_sa"

  echo "Creando Secret token asociado al ServiceAccount..."

  printf "apiVersion: v1\nkind: Secret\ntype: kubernetes.io/service-account-token\nmetadata:\n  name: %s\n  namespace: %s\n  annotations:\n    kubernetes.io/service-account.name: \"%s\"\n" \
    "$secret_name" "$namespace_sa" "$sa_name" > create_secret_sa.yaml

  kubectl apply -f create_secret_sa.yaml -n "$namespace_sa"

  echo "Esperando a que el Secret esté listo..."

  # Polling para verificar que el Secret tenga el campo token
  for i in {1..10}; do
    token=$(kubectl get secret "$secret_name" -n "$namespace_sa" -o jsonpath='{.data.token}' 2>/dev/null || echo "")
    if [ -n "$token" ]; then
      break
    fi
    echo "Intento $i: Secret token aún no disponible, esperando 3 segundos..."
    sleep 3
  done

  if [ -z "$token" ]; then
    echo "Error: El Secret token no está listo después de esperar. Abortando."
    exit 1
  fi

  echo "Secret token listo: $secret_name"

  echo "Asociando el Secret al ServiceAccount..."

  kubectl patch sa "$sa_name" -n "$namespace_sa" -p "{\"secrets\":[{\"name\":\"$secret_name\"}]}"

else
  echo "El ServiceAccount '$sa_name' ya existe en '$namespace_sa'."
fi

echo "Creando RoleBinding en namespace destino '$namespace_destino'..."

printf "apiVersion: rbac.authorization.k8s.io/v1\nkind: RoleBinding\nmetadata:\n  labels:\n    app.%s/part-of: azure-devops-service-connection\n  name: %s\n  namespace: %s\nroleRef:\n  apiGroup: rbac.authorization.k8s.io\n  kind: ClusterRole\n  name: edit\nsubjects:\n- kind: ServiceAccount\n  name: %s\n  namespace: %s\n" \
  "$app" "$rb_name" "$namespace_destino" "$sa_name" "$namespace_sa" > create_rb.yaml

kubectl apply -f create_rb.yaml -n "$namespace_destino"

echo "Obteniendo información del Secret..."

# Buscar el secret asociado al ServiceAccount
secret_name_existing=$(kubectl get sa "$sa_name" -n "$namespace_sa" -o jsonpath='{.secrets[0].name}' 2>/dev/null || echo "")

if [ -z "$secret_name_existing" ]; then
  # Si no hay secret asociado automáticamente, usar el que creamos
  secret_name_existing="$secret_name"
fi

echo "Secret asociado: $secret_name_existing"
echo "Imprimiendo JSON completo del Secret token:"
kubectl get secret "$secret_name_existing" -n "$namespace_sa" -o json

echo ""
echo "Resumen:"
echo "  ServiceAccount: $sa_name (namespace: $namespace_sa)"
echo "  RoleBinding: $rb_name (namespace: $namespace_destino)"
echo "  Secret: $secret_name_existing (namespace: $namespace_sa)"
