# 2026-12-22: a watch that says when Nhịp is switched off

Nhịp starts every run, so when its own Orca automation is switched off or deleted the factory stops and nothing reports it.
`setup-bots.sh` now also installs `nhip-watch.sh` outside the checkout and creates one automation, "Watch: <project> Nhịp
switched off", whose precheck looks every 30 minutes (8:00 to 22:00), alerts once per outage after two looks in a row, and
uses no model tokens while Nhịp is on. Rerunning `setup-bots.sh` updates it; the `stations` mode removes it.
