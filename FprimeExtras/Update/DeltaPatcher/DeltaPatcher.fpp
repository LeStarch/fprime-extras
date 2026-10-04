# Update/DeltaPatcher/DeltaPatcher.fpp:
#
# DeltaPatcher component: applies an uplinked SPatch delta file to an on-board old image, producing a new image file.
#
# Copyright (c) 2026 Michael Starch
#
# Licensed under the Apache License, Version 2.0. See LICENSE for details.
#
module Update {
    @ Applies an uplinked SPatch file to an on-board old image, producing a new image file suitable for
    @ Updater.UPDATE_IMAGE_FROM. The component is queued and its lifecycle is the DeltaPatchMachine state machine:
    @ on each `run` invocation the queue is drained (bounded), a `tick` signal is sent, and the queue is drained again
    @ so the tick's action — one bounded unit of work delegated to the DeltaCodec: CRC verification of up to
    @ DELTA_VERIFY_BYTES_PER_STEP bytes, or chunk work issuing at most DELTA_MAX_IO_PER_STEP media reads/writes —
    @ and the stage transition it produces complete within the same tick. Each unit of work performs blocking
    @ Os::File I/O on the rate-group thread, so `run` should be driven from a slow, non-critical rate group. `run`
    @ is mandatory and must be connected to exactly one rate group: it is the only place queued commands are
    @ dispatched, so an unconnected `run` leaves APPLY_PATCH unanswered, and a second driver would interleave patch
    @ steps (the port is guarded, so concurrent calls serialize rather than corrupt state).
    @
    @ The old image is never modified: old_file, patch_file and new_file must name distinct regular files (new_file may
    @ also be absent); directories, links and special files are rejected. Path arguments are declared
    @ FileNameStringSize but are deserialised in flight into FW_CMD_STRING_MAX_SIZE characters (an F Prime limitation),
    @ and the three together must fit FW_CMD_ARG_BUFFER_MAX_SIZE; operations keeps paths within those bounds.
    @ If the new file already holds a prefix of CRC-verified chunks (e.g. after a reboot), patching resumes at the
    @ first unverified chunk. RAM usage is fixed at construction and the engine never allocates.
    queued component DeltaPatcher {

        @ Lifecycle of the patch in progress; its actions delegate the work to the DeltaCodec
        state machine instance deltaPatchMachine: DeltaPatchMachine hook

        @ Rate-group tick: dispatches queued commands and state-machine signals, then performs one bounded unit of
        @ patch work through the state machine. Mandatory; connect exactly one rate group.
        guarded input port run: Svc.Sched

        @ Emitted on successful completion with (new_file, new_crc32). Left unconnected by default: operators install
        @ the image with updater.UPDATE_IMAGE_FROM. Must not be wired to worker.updateImage (updater owns the worker).
        output port patchComplete: UpdateFile

        @ Start applying patch_file to old_file writing new_file. Resumes if new_file already holds verified chunks.
        @ The command completes (OK or EXECUTION_ERROR) when the patch finishes or fails.
        async command APPLY_PATCH(
            old_file: string size FileNameStringSize @< Existing image (never modified)
            patch_file: string size FileNameStringSize @< Uplinked .spatch file
            new_file: string size FileNameStringSize @< Output image (created or extended)
        ) hook

        @ Abort an in-progress patch; the partial new_file is retained for later resume
        async command ABORT_PATCH() hook

        @ A patch has been accepted and started
        event PatchStarted(
            patch_file: string size FileNameStringSize @< Patch file
            old_file: string size FileNameStringSize @< Old image file
            new_file: string size FileNameStringSize @< New image file
            chunks: U32 @< Total chunks in the patch
        ) severity activity high format "Patch {} : {} -> {} started, {} chunks"

        @ Verified chunks already present in the new file were skipped
        event PatchResumed(
            new_file: string size FileNameStringSize @< New image file
            chunk: U32 @< First chunk to be patched
            total: U32 @< Total chunks in the patch
        ) severity activity high format "Resuming {} at chunk {} of {}"

        @ The patch was rejected before any chunk was applied
        event PatchRejected(
            status: DeltaPatchStatus @< Reason
        ) severity warning high format "Patch rejected: {}"

        @ The on-board old image does not match the patch header
        event OldImageMismatch(
            expected_crc: U32 @< CRC declared by the patch
            actual_crc: U32 @< CRC of the on-board old image (of the bytes read when it could not be read to expected_size)
            expected_size: FwSizeType @< Size declared by the patch
            actual_size: FwSizeType @< Size of the on-board old image
        ) severity warning high format "Old image mismatch: crc {x} != {x}, size {} != {}"

        @ A chunk failed to apply; patching stops
        event ChunkFailed(
            chunk: U32 @< Failing chunk index, or ChunksTotal for whole-image failures
            status: DeltaPatchStatus @< Reason
        ) severity warning high format "Chunk {} failed: {}"

        @ The new image was produced and verified
        event PatchComplete(
            new_file: string size FileNameStringSize @< New image file
            new_size: FwSizeType @< Size of the new image
            crc32: U32 @< CRC32 of the new image
        ) severity activity high format "Patch complete: {} ({} bytes, crc {x})"

        @ The operator aborted an in-progress patch
        event PatchAborted(
            chunk: U32 @< Next chunk that would have been applied
        ) severity activity high format "Patch aborted at chunk {}"

        @ An output created for a rejected command could not be removed
        event OutputRemoveFailed(
            new_file: string size FileNameStringSize @< New image file
        ) severity warning low format "Could not remove rejected output {}"

        @ ABORT_PATCH was received while no patch was in progress
        event AbortIgnored() severity warning low format "ABORT_PATCH ignored: no patch in progress"

        @ The patch lifecycle entered a state; the State channel carries the same value
        event StateEntered(
            entered: DeltaPatchState @< State entered
        ) severity activity low format "Patcher entered {}"

        @ A state-machine signal found the component queue full of commands and was dropped
        event SignalDropped(
            signalId: U32 @< DeltaPatchMachine signal id
        ) severity warning high format "State machine signal {} dropped: queue full"

        @ Current patcher state (DeltaPatchMachine state; IDLE between patches)
        telemetry State: DeltaPatchState update on change

        @ Chunks applied or verified so far
        telemetry ChunksDone: U32 update on change

        @ Chunks in the current patch
        telemetry ChunksTotal: U32 update on change

        @ New-image bytes written or verified so far
        telemetry BytesWritten: FwSizeType update on change

        @ Outcome of the last patch operation
        telemetry LastStatus: DeltaPatchStatus update on change

        ###############################################################################
        # Standard AC Ports: Required for Channels, Events, Commands, and Parameters  #
        ###############################################################################
        @ Port for requesting the current time
        time get port timeCaller

        @ Port for sending command registrations
        command reg port cmdRegOut

        @ Port for receiving commands
        command recv port cmdIn

        @ Port for sending command responses
        command resp port cmdResponseOut

        @ Port for sending textual representation of events
        text event port logTextOut

        @ Port for sending events to downlink
        event port logOut

        @ Port for sending telemetry channels to downlink
        telemetry port tlmOut
    }
}
