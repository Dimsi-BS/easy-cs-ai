# Several instances of one component on a VM

The format of version 2 is implemented and allows more than the validation accepts ([spec: config](../docs/spec-config.md#open-questions)).

**Several instances of one component on a VM** (two engines, two chat interfaces, a free `name`, designated by a `component_ref`): writable, refused by the validation (`duplicate_component`) because the state of layer 1 has one entry per component; no question in the session.
