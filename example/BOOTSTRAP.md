# Bootstrapping

To bootstrap, first template out argo-cd and apply to cluster. Probably also sealed-secrets.

Then emplate out this chart as os2ai:

helm template os2ai . | kubectl apply -f -

That pulls the lynchpin, argo-cd picks up this application, renders out sub-applications, etc etc. What a wonderful time to be alive.
