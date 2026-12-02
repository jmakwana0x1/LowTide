// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CryticAsserts} from "@chimera/CryticAsserts.sol";

import {TargetFunctions} from "./TargetFunctions.sol";

/// @title CryticTester
/// @notice The contract Echidna and Medusa deploy and fuzz: the Chimera target functions and properties, with
///         assertion failures reported the way both fuzzers read them (`make echidna`, `make medusa`).
contract CryticTester is TargetFunctions, CryticAsserts {
    /// @notice Deploys the handlers.
    constructor() payable {
        setup();
    }
}
