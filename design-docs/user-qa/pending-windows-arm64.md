# Windows support in the Odin release

**Status** Resolved on 2026-12-28

The user dropped Windows support for both amd64 and arm64. The Odin release
ships macOS and Linux archives for amd64 and arm64. Release staging and CI
follow those four targets. The migration audit tracks removal of the retained
Windows implementation in the following iteration.

The original question concerned only the ARM archive because the pinned Odin
compiler had no Windows arm64 target. The decision applies to both architectures.
See [the delivery design](../specs/design-odin-cli-delivery.md#decisions-and-deviations)
and [parity row D04](../../impl-plans/completed/odin-migration-parity.md#platform-and-delivery-coverage).
