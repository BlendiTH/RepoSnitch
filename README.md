<p align="center"> <img src="https://github.com/user-attachments/assets/2e7a72be-b8fd-4d91-acc9-2007642d6775" alt="RepoSnitch — Detect exposed secrets and vulnerable dependencies" width="100%"> </p> 

<p align="center"><small><i>Background photo by <a href="https://unsplash.com/@theshubhamdhage?utm_source=unsplash&utm_medium=referral&utm_content=creditCopyText">Shubham Dhage</a> on <a href="https://unsplash.com/photos/abstract-gradient-of-pink-purple-and-blue-hues-qQU2hOFtygg?utm_source=unsplash&utm_medium=referral&utm_content=creditCopyText">Unsplash</a></i></small></p>

<p align="center"> <b>Paste a public GitHub repository URL. Get back every leaked secret and every vulnerable dependency, ranked by severity.</b> </p> 

<p align="center">
  <img alt="Python 3.9+" src="https://img.shields.io/badge/Python-3.9%2B-3776AB?logo=python&logoColor=white">
  <img alt="Flask 3.0" src="https://img.shields.io/badge/Flask-3.0-3b808b?logo=flask&logoColor=white">
  <img alt="PostgreSQL" src="https://img.shields.io/badge/PostgreSQL-ready-4169E1?logo=postgresql&logoColor=white">
  <img alt="Terraform" src="https://img.shields.io/badge/IaC-Terraform-844FBA?logo=terraform&logoColor=white">
  <img alt="AWS" src="https://img.shields.io/badge/Cloud-AWS-FF9900">
  <img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-green">
</p> 

<p align="center">
  <a href="#demo">Demo</a> · 
  <a href="#features">Features</a> · 
  <a href="#how-it-works">How it works</a> · 
  <a href="#quick-start">Quick start</a> · 
  <a href="#deploying-to-aws-with-terraform">AWS deployment</a> · 
  <a href="#limitations">Limitations</a> 
</p>

---

## What is RepoSnitch?
 
Two of the most common _(and most preventable)_ security mistakes in software projects are **credentials committed to a repository** and **dependencies with known vulnerabilities**. RepoSnitch checks for both in a single scan:
 
1. **Secrets scan** → searches the repository's files for AWS keys, GitHub tokens, private keys and hardcoded passwords.
2. **Dependency scan** → reads the project's `requirements.txt` and `package.json` and checks every package version against the [OSV.dev](https://osv.dev) vulnerability database.
It is a small, readable cousin of tools like Gitleaks, TruffleHog and GitGuardian, built as a **3-tier web application** (web → app → database) and deployed to **AWS entirely with Terraform** as a cloud-architecture course project.

## Demo
 
> 🎬 **Demo video coming soon.**
