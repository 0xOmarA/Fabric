package import FabricCore

/// One history for an entire report process. A running process cannot occupy zero bytes, so
/// these reports must fail on that sample instead of publishing an artificially small reading.
package let processFootprint = FootprintReader(rejectZero: true)
