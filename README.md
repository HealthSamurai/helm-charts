# Health Samurai helm charts

This repository hosts Helm charts designed to simplify the deployment process of [Aidbox](https://www.health-samurai.io/docs/aidbox), [MPI](https://www.health-samurai.io/docs/aidbox/modules/mpi) in Kubernetes for Aidbox customers. Aidbox, a robust and scalable FHIR server, empowers healthcare providers and developers to manage healthcare data efficiently.

Our Helm charts streamline the deployment process, enabling easy configuration and customization while ensuring a seamless deployment experience within Kubernetes clusters. Whether you're a healthcare institution, developer, or DevOps engineer, these Helm charts provide a straightforward path to deploying Aidbox in your Kubernetes environment.

To get started, simply browse the collections below and follow the easy deployment instructions.

- [Aidbox](./aidbox)
- [Auditbox](./auditbox)
- [Interbox](./interbox)
- [MDM](./mdm)
- [PostgreSQL](./postgres)
- [Termbox](./termbox)

Smartbox / Payerbox (CMS-0057-F payer stack):

- [payerbox](./payerbox) — umbrella chart: the three services below plus two Aidbox instances
- [fhir-app-portal](./fhir-app-portal) — admin + developer portals
- [interop](./interop) — Payer-to-Payer and Provider Access APIs
- [prior-auth](./prior-auth) — CRD / DTR / PAS electronic prior authorization

***
Powered by [Health Samurai](http://www.health-samurai.io) | [Aidbox](http://www.health-samurai.io/aidbox) | [Fhirbase](http://www.health-samurai.io/fhirbase)
