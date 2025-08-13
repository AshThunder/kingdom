// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract AntKing is Ownable, ReentrancyGuard {
    // --- King Game Variables ---
    address public currentKing;
    uint256 public throneAmount; // Current King's throne amount
    mapping(address => uint256) public dashboard; // Withdrawable ETH earnings
    mapping(address => uint256) public passiveIncome; // Withdrawable ANT tokens
    mapping(address => uint256) public referralEarnings; // Withdrawable referral ETH earnings
    bool public isGameActive; // Tracks if there is a King
    uint256 public withdrawalFee = 12; // 12% fee on ETH withdrawal
    uint256 public jackpotFee = 5; // 5% to jackpot
    uint256 public referralFee = 5; // 5% to referrer
    uint256 public constant INITIAL_THRONE_AMOUNT = 5 ether;
    uint256 public constant KING_CUT = 100; // 100% to current King or challenger
    uint256 public constant OWNER_CUT = 0; // 0% to contract owner during gameplay
    uint256 public constant DISSOLVE_KING_CUT = 50; // 50% to current King on dissolution
    uint256 public constant DISSOLVE_JACKPOT_CUT = 25; // 25% to jackpot on dissolution
    uint256 public constant DISSOLVE_OWNER_CUT = 25; // 25% to owner on dissolution
    uint256 public constant THRONE_MULTIPLIER = 14286; // 42.86% gain (14286/10000 = 1.4286)
    uint256 public constant THRONE_DIVISOR = 10000; // Denominator for percentage
    uint256 public jackpotBalance; // Accumulated jackpot amount
    uint256 public constant JACKPOT_ELIGIBILITY = 24 hours; // 24 hours for jackpot eligibility

    // --- Referrals ---
    mapping(address => address) public referrals; // player => referrer
    mapping(address => uint256) public referralCount; // Number of referees per referrer

    // Enhanced referral tracking
    mapping(address => uint256) public lifetimeReferralEarnings; // Cumulative referral earnings (all-time)
    mapping(address => uint256) public referralVolume; // Total referred withdrawal volume that generated fees
    mapping(address => uint256) public referralWithdrawalsCount; // Number of withdrawals by referees that generated fees
    mapping(address => uint256) public firstReferralAt; // First time referrer earned/ref activity
    mapping(address => uint256) public lastReferralAt; // Last time referrer earned/ref activity
    mapping(address => uint256) public firstReferredAt; // When a player’s referrer was set

    IERC20 public antToken; // ANT token contract
    uint256 public dailyTokenReward; // Tokens awarded per day to King
    mapping(address => uint256) public lastKingRewardTime; // Last reward time per King

    // --- Structs ---
    struct Reign {
        address king;
        uint256 startTime;
        uint256 endTime;
        uint256 throneAmount;
        uint256 ethEarnings;
        uint256 tokenEarnings;
    }

    // --- Storage ---
    Reign public lastReign; // Stores the most recent reign
    uint256 public kingStartTime; // Start time of current King's reign

    // --- Events ---
    event NewKing(address indexed newKing, uint256 throneAmount, uint256 timestamp);
    event KingdomDissolved(address indexed dissolver, address indexed oldKing, uint256 throneAmount, uint256 timestamp);
    event Withdrawn(address indexed user, string assetType, uint256 amount, uint256 ownerFee, uint256 jackpotFee, uint256 referralFee, uint256 timestamp);
    event PassiveIncomeUpdated(address indexed king, uint256 amount, uint256 timestamp);
    event PoolFunded(address indexed owner, uint256 amount, uint256 timestamp);
    event PoolWithdrawn(address indexed owner, uint256 amount, uint256 timestamp);
    event DailyRewardSet(uint256 newReward, uint256 timestamp);
    event JackpotAwarded(address indexed king, uint256 amount, uint256 timestamp);
    event Referred(address indexed player, address indexed referrer, uint256 timestamp);
    event FeesUpdated(uint256 withdrawalFee, uint256 jackpotFee, uint256 referralFee, uint256 timestamp);
    event ReferralEarningsUpdated(address indexed referrer, uint256 amount, uint256 timestamp);
    event ReferralVolumeUpdated(address indexed referrer, address indexed referee, uint256 refereeAmount, uint256 feeAmount, uint256 timestamp);

    // --- Modifier ---
    modifier updatePassiveIncomeWhenNeeded() {
        if (isGameActive && currentKing != address(0)) {
            uint256 timeElapsed = block.timestamp - lastKingRewardTime[currentKing];
            if (timeElapsed >= 1 days) {
                uint256 daysPassed = timeElapsed / 1 days;
                uint256 reward = daysPassed * dailyTokenReward;
                passiveIncome[currentKing] += reward;
                lastKingRewardTime[currentKing] += daysPassed * 1 days;
                emit PassiveIncomeUpdated(currentKing, reward, block.timestamp);
            }
        }
        _;
    }

    constructor(address _antToken) Ownable(msg.sender) {
        antToken = IERC20(_antToken);
        isGameActive = false;
        throneAmount = INITIAL_THRONE_AMOUNT;
        dailyTokenReward = 100 * 10**18; // Default: 100 ANT/day (assuming 18 decimals)
    }

    // --- Referrer binding ---

    // Allow users to set a referrer once, any time before/after joining.
    function setReferrer(address referrer) external {
        require(referrals[msg.sender] == address(0), "Referrer already set");
        require(referrer != address(0) && referrer != msg.sender, "Invalid referrer");
        referrals[msg.sender] = referrer;
        referralCount[referrer] += 1;
        firstReferredAt[msg.sender] = block.timestamp;
        if (firstReferralAt[referrer] == 0) {
            firstReferralAt[referrer] = block.timestamp;
        }
        emit Referred(msg.sender, referrer, block.timestamp);
    }

    // --- King Game Functions ---

    function becomeKing(address referrer) external payable nonReentrant updatePassiveIncomeWhenNeeded {
        require(msg.sender != currentKing, "Current King cannot become King");
        require(msg.value >= throneAmount, "Must pay at least current throne amount");

        // Handle referral link (lenient, one-time set; no revert if user already has a referrer)
        if (referrals[msg.sender] == address(0)) {
            if (referrer != address(0) && referrer != msg.sender) {
                referrals[msg.sender] = referrer;
                referralCount[referrer] += 1;
                firstReferredAt[msg.sender] = block.timestamp;
                if (firstReferralAt[referrer] == 0) {
                    firstReferralAt[referrer] = block.timestamp;
                }
                emit Referred(msg.sender, referrer, block.timestamp);
            }
        }

        // Check if current king is eligible for jackpot
        if (isGameActive && block.timestamp >= kingStartTime + JACKPOT_ELIGIBILITY && jackpotBalance > 0) {
            dashboard[currentKing] += jackpotBalance;
            emit JackpotAwarded(currentKing, jackpotBalance, block.timestamp);
            jackpotBalance = 0;
        }

        if (!isGameActive) {
            require(msg.value == INITIAL_THRONE_AMOUNT, "Must pay 5 ETH for initial throne");
            currentKing = msg.sender;
            throneAmount = (INITIAL_THRONE_AMOUNT * THRONE_MULTIPLIER) / THRONE_DIVISOR; // Set to 7.143 ETH
            isGameActive = true;
            kingStartTime = block.timestamp;
            lastKingRewardTime[msg.sender] = block.timestamp;
            lastReign = Reign(msg.sender, block.timestamp, 0, throneAmount, 0, 0);
        } else {
            lastReign.endTime = block.timestamp;
            lastReign.ethEarnings += throneAmount;
            lastReign.tokenEarnings = passiveIncome[currentKing];

            uint256 kingPayout = (throneAmount * KING_CUT) / 100;
            uint256 ownerPayout = (msg.value * OWNER_CUT) / 100;
            if (kingPayout > 0) {
                dashboard[currentKing] += kingPayout;
            }
            if (ownerPayout > 0) {
                dashboard[owner()] += ownerPayout;
            }

            currentKing = msg.sender;
            throneAmount = (msg.value * THRONE_MULTIPLIER) / THRONE_DIVISOR;
            kingStartTime = block.timestamp;
            lastKingRewardTime[msg.sender] = block.timestamp;
            lastReign = Reign(msg.sender, block.timestamp, 0, throneAmount, 0, 0);
        }

        emit NewKing(msg.sender, throneAmount, block.timestamp);
    }

    function dissolveKingdom() external payable nonReentrant updatePassiveIncomeWhenNeeded {
        require(isGameActive, "No kingdom to dissolve");
        require(msg.sender != currentKing, "Current King cannot dissolve");
        require(msg.value == throneAmount * 4, "Must pay 4 times throne amount");

        // Check if current king is eligible for jackpot
        if (block.timestamp >= kingStartTime + JACKPOT_ELIGIBILITY && jackpotBalance > 0) {
            dashboard[currentKing] += jackpotBalance;
            emit JackpotAwarded(currentKing, jackpotBalance, block.timestamp);
            jackpotBalance = 0;
        }

        lastReign.endTime = block.timestamp;
        lastReign.tokenEarnings = passiveIncome[currentKing];

        uint256 kingPayout = (msg.value * DISSOLVE_KING_CUT) / 100;
        uint256 jackpotPayout = (msg.value * DISSOLVE_JACKPOT_CUT) / 100;
        uint256 ownerPayout = (msg.value * DISSOLVE_OWNER_CUT) / 100;
        if (kingPayout > 0) {
            dashboard[currentKing] += kingPayout;
        }
        if (jackpotPayout > 0) {
            jackpotBalance += jackpotPayout;
        }
        if (ownerPayout > 0) {
            dashboard[owner()] += ownerPayout;
        }

        address oldKing = currentKing;
        currentKing = address(0);
        throneAmount = INITIAL_THRONE_AMOUNT;
        isGameActive = false;
        kingStartTime = 0;
        lastKingRewardTime[oldKing] = block.timestamp;

        emit KingdomDissolved(msg.sender, oldKing, throneAmount, block.timestamp);
    }

    function resetJackpot() external nonReentrant updatePassiveIncomeWhenNeeded {
        require(isGameActive, "No active game");
        require(currentKing != address(0), "No King");
        require(block.timestamp >= kingStartTime + JACKPOT_ELIGIBILITY, "King not eligible yet");

        if (jackpotBalance > 0) {
            dashboard[currentKing] += jackpotBalance;
            emit JackpotAwarded(currentKing, jackpotBalance, block.timestamp);
            jackpotBalance = 0;
        }
    }

    // Withdraw ETH earnings from dashboard with fees
    function withdrawETH() external nonReentrant updatePassiveIncomeWhenNeeded {
        uint256 amount = dashboard[msg.sender];
        require(amount > 0, "No ETH to withdraw");

        // Calculate fees and payouts
        uint256 ownerFeeAmount = (amount * withdrawalFee) / 100;
        uint256 jackpotFeeAmount = (amount * jackpotFee) / 100;
        address ref = referrals[msg.sender];
        uint256 referralFeeAmount = ref != address(0) ? (amount * referralFee) / 100 : 0;
        uint256 playerPayout = amount - ownerFeeAmount - jackpotFeeAmount - referralFeeAmount;

        // Zero out before effects
        dashboard[msg.sender] = 0;

        // Distribute fees/credits
        jackpotBalance += jackpotFeeAmount;
        if (ownerFeeAmount > 0) {
            dashboard[owner()] += ownerFeeAmount;
        }
        if (referralFeeAmount > 0) {
            referralEarnings[ref] += referralFeeAmount;
            lifetimeReferralEarnings[ref] += referralFeeAmount;
            referralVolume[ref] += amount; // track gross withdrawal volume that generated fee
            referralWithdrawalsCount[ref] += 1;
            if (firstReferralAt[ref] == 0) {
                firstReferralAt[ref] = block.timestamp;
            }
            lastReferralAt[ref] = block.timestamp;
            emit ReferralEarningsUpdated(ref, referralFeeAmount, block.timestamp);
            emit ReferralVolumeUpdated(ref, msg.sender, amount, referralFeeAmount, block.timestamp);
        }

        // Payout
        if (playerPayout > 0) {
            (bool sent, ) = payable(msg.sender).call{value: playerPayout}("");
            require(sent, "ETH transfer failed");
        }

        emit Withdrawn(msg.sender, "ETH", playerPayout, ownerFeeAmount, jackpotFeeAmount, referralFeeAmount, block.timestamp);
    }

    // Withdraw ANT tokens from passive income
    function withdrawTokens() external nonReentrant updatePassiveIncomeWhenNeeded {
        uint256 amount = passiveIncome[msg.sender];
        require(amount > 0, "No tokens to withdraw");
        require(antToken.balanceOf(address(this)) >= amount, "Insufficient pool balance");

        passiveIncome[msg.sender] = 0;
        bool success = antToken.transfer(msg.sender, amount);
        require(success, "Token withdrawal failed");

        emit Withdrawn(msg.sender, "ANT", amount, 0, 0, 0, block.timestamp);
    }

    // Withdraw referral earnings
    function withdrawReferralEarnings() external nonReentrant updatePassiveIncomeWhenNeeded {
        uint256 amount = referralEarnings[msg.sender];
        require(amount > 0, "No referral earnings to withdraw");

        referralEarnings[msg.sender] = 0;
        (bool sent, ) = payable(msg.sender).call{value: amount}("");
        require(sent, "ETH transfer failed");

        emit Withdrawn(msg.sender, "Referral", amount, 0, 0, 0, block.timestamp);
    }

    // Owner: Fund passive income pool
    function fundPool(uint256 amount) external onlyOwner {
        require(amount > 0, "Amount must be greater than 0");
        bool success = antToken.transferFrom(msg.sender, address(this), amount);
        require(success, "Token transfer failed");
        emit PoolFunded(msg.sender, amount, block.timestamp);
    }

    // Owner: Withdraw excess tokens from pool
    function withdrawPool(uint256 amount) external onlyOwner {
        require(antToken.balanceOf(address(this)) >= amount, "Insufficient pool balance");
        bool success = antToken.transfer(msg.sender, amount);
        require(success, "Token withdrawal failed");
        emit PoolWithdrawn(msg.sender, amount, block.timestamp);
    }

    // Owner: Set daily token reward
    function setDailyTokenReward(uint256 newReward) external onlyOwner updatePassiveIncomeWhenNeeded {
        dailyTokenReward = newReward;
        emit DailyRewardSet(newReward, block.timestamp);
    }

    // Owner: Set fees
    function setFees(uint256 _withdrawalFee, uint256 _jackpotFee, uint256 _referralFee) external onlyOwner {
        require(_withdrawalFee + _jackpotFee + _referralFee <= 50, "Total fees exceed 50%");
        withdrawalFee = _withdrawalFee;
        jackpotFee = _jackpotFee;
        referralFee = _referralFee;
        emit FeesUpdated(_withdrawalFee, _jackpotFee, _referralFee, block.timestamp);
    }

    // --- View Functions ---

    function getContractBalance() external view returns (uint256) {
        return address(this).balance;
    }

    function getReferrerOf(address user) external view returns (address) {
        return referrals[user];
    }

    function getReferralStats(address user) external view returns (
        address referrer,
        uint256 count,
        uint256 balance
    ) {
        return (
            referrals[user],
            referralCount[user],
            referralEarnings[user]
        );
    }

    // Extended stats for referrers
    function getReferralStatsV2(address referrer) external view returns (
        uint256 count,
        uint256 pendingReferralEarnings,
        uint256 lifetimeEarnings,
        uint256 totalReferredVolume,
        uint256 withdrawalsCount,
        uint256 firstAt,
        uint256 lastAt
    ) {
        return (
            referralCount[referrer],
            referralEarnings[referrer],
            lifetimeReferralEarnings[referrer],
            referralVolume[referrer],
            referralWithdrawalsCount[referrer],
            firstReferralAt[referrer],
            lastReferralAt[referrer]
        );
    }

    function getUserReferralBindingInfo(address user) external view returns (
        address referrer,
        uint256 boundAt
    ) {
        return (referrals[user], firstReferredAt[user]);
    }

    function getLastReign() external view returns (
        address king,
        uint256 startTime,
        uint256 endTime,
        uint256 reignThroneAmount,
        uint256 ethEarnings,
        uint256 tokenEarnings
    ) {
        return (
            lastReign.king,
            lastReign.startTime,
            lastReign.endTime,
            lastReign.throneAmount,
            lastReign.ethEarnings,
            lastReign.tokenEarnings
        );
    }

    function getCurrentKingPassiveIncome() external view returns (uint256) {
        if (!isGameActive || currentKing == address(0)) return 0;
        uint256 timeElapsed = block.timestamp - lastKingRewardTime[currentKing];
        uint256 daysPassed = timeElapsed / 1 days;
        uint256 pendingReward = daysPassed * dailyTokenReward;
        return passiveIncome[currentKing] + pendingReward;
    }

    function getJackpotEligibility() external view returns (bool, uint256) {
        if (!isGameActive || currentKing == address(0)) return (false, 0);
        uint256 timeHeld = block.timestamp - kingStartTime;
        return (timeHeld >= JACKPOT_ELIGIBILITY, jackpotBalance);
    }

    function getCurrentFees() external view returns (uint256, uint256, uint256) {
        return (withdrawalFee, jackpotFee, referralFee);
    }

    receive() external payable {}
}