const { ethers } = require("hardhat");

async function main() {
  const antToken = process.env.ANT_TOKEN;
  if (!antToken) {
    throw new Error("Please set ANT_TOKEN env var to the ERC20 ANT token address");
  }

  const [deployer] = await ethers.getSigners();
  console.log("Deploying AntKing with account:", deployer.address);

  const AntKing = await ethers.getContractFactory("AntKing");
  const antKing = await AntKing.deploy(antToken);
  await antKing.waitForDeployment();

  const address = await antKing.getAddress();
  console.log("AntKing deployed at:", address);

  // Optional sanity checks
  const fees = await antKing.getCurrentFees();
  console.log("Current fees (withdrawal, jackpot, referral):", fees);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});