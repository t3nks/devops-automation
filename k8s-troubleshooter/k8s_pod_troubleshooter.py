#!/usr/bin/env python3
"""
Kubernetes Pod Troubleshooting Script

This script automates the following troubleshooting tasks:
1. Identifies pods in non-running state
2. Identifies the nodes where the pods are failing or have failed
3. Lists the events for the failing pods
4. Lists the events for the affected nodes
5. Extracts the last 100 lines from the pod's logs

Requirements:
- kubectl configured with access to the cluster
- kubernetes Python library installed
- Appropriate RBAC permissions to view pods, nodes, events, and logs
"""

import sys
from datetime import datetime
from kubernetes import client, config
from kubernetes.client.rest import ApiException
import json


class K8sTroubleshooter:
    def __init__(self):
        """Initialize Kubernetes client"""
        try:
            # Try to load kube config
            config.load_kube_config()
            print("[OK] Successfully loaded kubeconfig")
        except Exception as e:
            try:
                # If running inside a cluster, use in-cluster config
                config.load_incluster_config()
                print("[OK] Successfully loaded in-cluster config")
            except Exception as e2:
                print(f"[ERROR] Could not load Kubernetes configuration")
                print(f"  Kubeconfig error: {e}")
                print(f"  In-cluster config error: {e2}")
                sys.exit(1)

        self.v1 = client.CoreV1Api()
        self.current_context = config.list_kube_config_contexts()[1]['name']
        print(f"  Current context: {self.current_context}\n")

    def get_non_running_pods(self, namespace=None):
        """
        Identify all pods that are not in Running state
        
        Args:
            namespace: Specific namespace to check (None for all namespaces)
            
        Returns:
            List of pod objects in non-running state
        """
        print("="*80)
        print("STEP 1: IDENTIFYING NON-RUNNING PODS")
        print("="*80)
        
        non_running_pods = []
        
        try:
            if namespace:
                pods = self.v1.list_namespaced_pod(namespace)
            else:
                pods = self.v1.list_pod_for_all_namespaces()
            
            for pod in pods.items:
                # Consider pods that are not in Running or Succeeded state
                phase = pod.status.phase
                if phase not in ['Running', 'Succeeded']:
                    non_running_pods.append(pod)
                    continue
                
                # Also check container statuses for Running pods
                if pod.status.container_statuses:
                    for container in pod.status.container_statuses:
                        if not container.ready or container.restart_count > 5:
                            non_running_pods.append(pod)
                            break
            
            if non_running_pods:
                print(f"\n[FOUND] {len(non_running_pods)} pod(s) in problematic state:\n")
                
                for pod in non_running_pods:
                    status_reason = self._get_pod_status_reason(pod)
                    restart_count = self._get_total_restart_count(pod)
                    
                    print(f"  - Pod: {pod.metadata.name}")
                    print(f"    Namespace: {pod.metadata.namespace}")
                    print(f"    Status: {pod.status.phase}")
                    print(f"    Reason: {status_reason}")
                    print(f"    Node: {pod.spec.node_name or 'Not assigned'}")
                    print(f"    Restarts: {restart_count}")
                    print(f"    Age: {self._calculate_age(pod.metadata.creation_timestamp)}")
                    print()
            else:
                print("\n[OK] All pods are in healthy state (Running or Succeeded)")
            
            return non_running_pods
            
        except ApiException as e:
            print(f"[ERROR] Failed to fetch pods: {e}")
            return []

    def _get_pod_status_reason(self, pod):
        """Extract human-readable status reason from pod"""
        if pod.status.reason:
            return pod.status.reason
        
        if pod.status.container_statuses:
            for container in pod.status.container_statuses:
                if container.state.waiting:
                    return f"Waiting: {container.state.waiting.reason}"
                elif container.state.terminated:
                    return f"Terminated: {container.state.terminated.reason}"
        
        return pod.status.phase

    def _get_total_restart_count(self, pod):
        """Calculate total restart count for all containers in pod"""
        total = 0
        if pod.status.container_statuses:
            for container in pod.status.container_statuses:
                total += container.restart_count
        return total

    def _calculate_age(self, creation_timestamp):
        """Calculate age of resource"""
        now = datetime.now(creation_timestamp.tzinfo)
        age = now - creation_timestamp
        
        days = age.days
        hours = age.seconds // 3600
        minutes = (age.seconds % 3600) // 60
        
        if days > 0:
            return f"{days}d {hours}h"
        elif hours > 0:
            return f"{hours}h {minutes}m"
        else:
            return f"{minutes}m"

    def identify_affected_nodes(self, pods):
        """
        Identify nodes where failing pods are located
        
        Args:
            pods: List of pod objects
            
        Returns:
            Set of node names
        """
        print("="*80)
        print("STEP 2: IDENTIFYING AFFECTED NODES")
        print("="*80)
        
        node_names = set()
        pod_node_mapping = {}
        
        for pod in pods:
            node_name = pod.spec.node_name
            if node_name:
                node_names.add(node_name)
                if node_name not in pod_node_mapping:
                    pod_node_mapping[node_name] = []
                pod_node_mapping[node_name].append(pod.metadata.name)
        
        if node_names:
            print(f"\n[FOUND] {len(node_names)} affected node(s):\n")
            
            for node_name in node_names:
                try:
                    node = self.v1.read_node(node_name)
                    
                    # Get node conditions
                    conditions = {}
                    for condition in node.status.conditions:
                        conditions[condition.type] = condition.status
                    
                    # Get node taints
                    taints = []
                    if node.spec.taints:
                        for taint in node.spec.taints:
                            taints.append(f"{taint.key}={taint.value}:{taint.effect}")
                    
                    print(f"  - Node: {node_name}")
                    print(f"    Ready: {conditions.get('Ready', 'Unknown')}")
                    print(f"    Memory Pressure: {conditions.get('MemoryPressure', 'Unknown')}")
                    print(f"    Disk Pressure: {conditions.get('DiskPressure', 'Unknown')}")
                    print(f"    PID Pressure: {conditions.get('PIDPressure', 'Unknown')}")
                    print(f"    Taints: {', '.join(taints) if taints else 'None'}")
                    print(f"    Affected Pods: {', '.join(pod_node_mapping[node_name])}")
                    print()
                    
                except ApiException as e:
                    print(f"  - Node: {node_name} (Could not fetch details: {e.reason})")
                    print()
        else:
            print("\n[OK] No nodes are affected (pods not scheduled to nodes)")
        
        return node_names

    def get_pod_events(self, pods):
        """
        List events for failing pods
        
        Args:
            pods: List of pod objects
        """
        print("="*80)
        print("STEP 3: LISTING POD EVENTS")
        print("="*80)
        
        for pod in pods:
            print(f"\nEvents for pod: {pod.metadata.namespace}/{pod.metadata.name}")
            print("-" * 80)
            
            try:
                events = self.v1.list_namespaced_event(
                    namespace=pod.metadata.namespace,
                    field_selector=f"involvedObject.name={pod.metadata.name},involvedObject.kind=Pod"
                )
                
                if events.items:
                    # Sort events by timestamp (most recent last)
                    sorted_events = sorted(
                        events.items,
                        key=lambda x: x.last_timestamp or x.event_time or datetime.min.replace(tzinfo=None)
                    )
                    
                    for event in sorted_events[-10:]:  # Show last 10 events
                        timestamp = event.last_timestamp or event.event_time
                        age = self._calculate_age(timestamp) if timestamp else "Unknown"
                        
                        print(f"  [{age}] {event.type}: {event.reason}")
                        print(f"    Message: {event.message}")
                        print()
                else:
                    print("  No events found for this pod")
                    print()
                    
            except ApiException as e:
                print(f"  [ERROR] Failed to fetch events: {e.reason}")
                print()

    def get_node_events(self, node_names):
        """
        List events for affected nodes
        
        Args:
            node_names: Set of node names
        """
        print("="*80)
        print("STEP 4: LISTING NODE EVENTS")
        print("="*80)
        
        for node_name in node_names:
            print(f"\nEvents for node: {node_name}")
            print("-" * 80)
            
            try:
                events = self.v1.list_event_for_all_namespaces(
                    field_selector=f"involvedObject.name={node_name},involvedObject.kind=Node"
                )
                
                if events.items:
                    # Sort events by timestamp (most recent last)
                    sorted_events = sorted(
                        events.items,
                        key=lambda x: x.last_timestamp or x.event_time or datetime.min.replace(tzinfo=None)
                    )
                    
                    for event in sorted_events[-10:]:  # Show last 10 events
                        timestamp = event.last_timestamp or event.event_time
                        age = self._calculate_age(timestamp) if timestamp else "Unknown"
                        
                        print(f"  [{age}] {event.type}: {event.reason}")
                        print(f"    Message: {event.message}")
                        print()
                else:
                    print("  No events found for this node")
                    print()
                    
            except ApiException as e:
                print(f"  [ERROR] Failed to fetch events: {e.reason}")
                print()

    def get_pod_logs(self, pods, lines=100, save_to_file=True):
        """
        Extract logs from failing pods
        
        Args:
            pods: List of pod objects
            lines: Number of log lines to extract (default: 100)
            save_to_file: Whether to save logs to files (default True)
        """
        print("="*80)
        print(f"STEP 5: EXTRACTING POD LOGS (Last {lines} lines)")
        print("="*80)
        
        # Create logs directory if saving to file
        if save_to_file:
            import os
            logs_dir = "logs"
            os.makedirs(logs_dir, exist_ok=True)
            timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
            print(f"\nSaving logs to: {logs_dir}/\n")
        
        for pod in pods:
            print(f"\nLogs for pod: {pod.metadata.namespace}/{pod.metadata.name}")
            print("-" * 80)
            
            # Get all containers in the pod
            containers = []
            if pod.spec.containers:
                containers.extend([c.name for c in pod.spec.containers])
            
            for container_name in containers:
                print(f"\n  Container: {container_name}")
                print("  " + "-" * 76)
                
                logs_content = None
                log_status = None
                
                try:
                    # Try to get current logs
                    logs = self.v1.read_namespaced_pod_log(
                        name=pod.metadata.name,
                        namespace=pod.metadata.namespace,
                        container=container_name,
                        tail_lines=lines
                    )
                    
                    if logs:
                        logs_content = logs
                        log_lines = logs.split('\n')
                        for line in log_lines:
                            print(f"  {line}")
                    else:
                        log_status = "No logs available"
                        print(f"  {log_status}")
                    
                except ApiException as e:
                    # If current logs fail, try previous container logs
                    if e.status == 400 or 'ContainerCreating' in str(e):
                        log_status = f"Container not ready yet: {e.reason}"
                        print(f"  [INFO] {log_status}")
                    else:
                        try:
                            print(f"  [INFO] Attempting to fetch previous container logs...")
                            logs = self.v1.read_namespaced_pod_log(
                                name=pod.metadata.name,
                                namespace=pod.metadata.namespace,
                                container=container_name,
                                previous=True,
                                tail_lines=lines
                            )
                            
                            if logs:
                                logs_content = logs
                                log_lines = logs.split('\n')
                                for line in log_lines:
                                    print(f"  {line}")
                            else:
                                log_status = "No previous logs available"
                                print(f"  {log_status}")
                                
                        except ApiException as e2:
                            log_status = f"Error fetching logs: {e2.reason}"
                            print(f"  [ERROR] {log_status}")
                
                # Save logs to file
                if save_to_file:
                    log_filename = f"{logs_dir}/{pod.metadata.namespace}_{pod.metadata.name}_{container_name}_{timestamp}.log"
                    try:
                        with open(log_filename, 'w') as f:
                            if logs_content:
                                f.write(logs_content)
                            else:
                                f.write(f"# {log_status}\n")
                        print(f"  Saved to: {log_filename}")
                    except Exception as e:
                        print(f"  [WARN] Failed to save log file: {e}")
                
                print()

    def generate_report(self, pods, output_file="k8s_troubleshooting_report.json"):
        """Generate a JSON report of the troubleshooting session"""
        report = {
            "timestamp": datetime.now().isoformat(),
            "context": self.current_context,
            "summary": {
                "total_problematic_pods": len(pods),
                "namespaces": list(set([p.metadata.namespace for p in pods])),
                "affected_nodes": list(set([p.spec.node_name for p in pods if p.spec.node_name]))
            },
            "pods": []
        }
        
        for pod in pods:
            pod_info = {
                "name": pod.metadata.name,
                "namespace": pod.metadata.namespace,
                "status": pod.status.phase,
                "reason": self._get_pod_status_reason(pod),
                "node": pod.spec.node_name,
                "restarts": self._get_total_restart_count(pod),
                "age": self._calculate_age(pod.metadata.creation_timestamp)
            }
            report["pods"].append(pod_info)
        
        with open(output_file, 'w') as f:
            json.dump(report, f, indent=2)
        
        print(f"\n[OK] Troubleshooting report saved to: {output_file}")


def main():
    """Main execution function"""
    print("="*80)
    print("KUBERNETES POD TROUBLESHOOTING SCRIPT")
    print("="*80)
    print()
    
    # Initialize troubleshooter
    troubleshooter = K8sTroubleshooter()
    
    # Step 1: Identify non-running pods
    non_running_pods = troubleshooter.get_non_running_pods()
    
    if not non_running_pods:
        print("\n" + "="*80)
        print("[OK] TROUBLESHOOTING COMPLETE - NO ISSUES FOUND")
        print("="*80)
        return
    
    # Step 2: Identify affected nodes
    affected_nodes = troubleshooter.identify_affected_nodes(non_running_pods)
    
    # Step 3: Get pod events
    troubleshooter.get_pod_events(non_running_pods)
    
    # Step 4: Get node events
    if affected_nodes:
        troubleshooter.get_node_events(affected_nodes)
    
    # Step 5: Get pod logs
    troubleshooter.get_pod_logs(non_running_pods, lines=100)
    
    # Generate report
    print("\n" + "="*80)
    print("GENERATING TROUBLESHOOTING REPORT")
    print("="*80)
    troubleshooter.generate_report(non_running_pods)
    
    # Summary
    print("\n" + "="*80)
    print("TROUBLESHOOTING COMPLETE")
    print("="*80)
    print()
    print("SUMMARY:")
    print(f"  Total problematic pods: {len(non_running_pods)}")
    print(f"  Affected nodes: {len(affected_nodes)}")
    print(f"  Affected namespaces: {', '.join(set([p.metadata.namespace for p in non_running_pods]))}")
    print()
    
    # Break down by status
    status_count = {}
    for pod in non_running_pods:
        status = pod.status.phase
        status_count[status] = status_count.get(status, 0) + 1
    
    if status_count:
        print("PODS BY STATUS:")
        for status, count in sorted(status_count.items()):
            print(f"  {status}: {count}")
        print()
    
    print("Full report saved to: k8s_troubleshooting_report.json")
    print()
    print("="*80)
    print("NEXT STEPS:")
    print("  1. Review the events above to identify root causes")
    print("  2. Check the JSON report for detailed pod information")
    print("  3. Fix issues and re-run this script to verify")
    print("="*80)


if __name__ == "__main__":
    main()

